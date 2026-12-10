"""Mini API qui pilote l'Apple TV via pyatv (protocole Companion) :
réveil + ouverture d'un lien Infuse, et télécommande.
Donne aussi l'état du serveur (mémoire, charge), lu dans /proc qui reflète l'hôte,
et prépare les mises à jour des homebrews PS3 : télécharge le .pkg depuis GitHub
et le met à disposition de webMAN MOD sur le réseau local.
Réveille aussi les consoles (Wake-on-LAN) et lit l'état des PS4/PS5 (protocole de découverte Remote Play).
Liste enfin les jeux installés sur la PS4 et leurs jaquettes, lus par le serveur FTP de GoldHEN.

Variables d'environnement :
  ATV_HOST      adresse IP de l'Apple TV
  API_TOKEN     jeton exigé dans l'en-tête "Authorization: Bearer <jeton>"
  STORAGE_PATH  fichier des identifiants d'association pyatv (défaut : /data/pyatv.conf)
  PORT          port d'écoute (défaut : 8765)
  LAN_BASE_URL  adresse du relais vue depuis le réseau local, pour la PS3
                (ex. http://192.168.10.100:8765)
  PACKAGES_DIR  dossier des .pkg préparés pour la PS3 (défaut : /data/ps3pkgs)
"""

import asyncio
import hmac
import io
import struct
import logging
import os
import ipaddress
import re
import socket
from ftplib import FTP
from urllib.parse import urlparse

import aiohttp
import pyatv
from aiohttp import web
from pyatv import exceptions
from pyatv.const import FeatureName, FeatureState, PowerState
from pyatv.interface import DeviceListener
from pyatv.storage.file_storage import FileStorage

ATV_HOST = os.environ["ATV_HOST"]
API_TOKEN = os.environ["API_TOKEN"]
STORAGE_PATH = os.environ.get("STORAGE_PATH", "/data/pyatv.conf")
PORT = int(os.environ.get("PORT", "8765"))
LAN_BASE_URL = os.environ.get("LAN_BASE_URL", "").rstrip("/")
PACKAGES_DIR = os.environ.get("PACKAGES_DIR", "/data/ps3pkgs")

# Seuls les paquets publiés par aldostools (webMAN MOD, IRISMAN…) peuvent être préparés.
ALLOWED_PACKAGE_PREFIX = "/aldostools/"
PACKAGE_NAME = re.compile(r"^[A-Za-z0-9._-]+\.pkg$")
MAX_PACKAGE_SIZE = 300 * 1024 * 1024

MAC_ADDRESS = re.compile(r"^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$")
# Adresses de diffusion pour le Wake-on-LAN, séparées par des virgules.
WOL_BROADCASTS = [a.strip() for a in os.environ.get("WOL_BROADCASTS", "255.255.255.255").split(",") if a.strip()]

# Seuls les liens Infuse peuvent être ouverts, pour éviter de lancer n'importe quoi sur la TV.
ALLOWED_PREFIXES = ("infuse://",)

# Commandes de télécommande acceptées -> méthode de atv.remote_control.
REMOTE_COMMANDS = {
    "up", "down", "left", "right", "select", "menu", "home",
    "play_pause", "skip_forward", "skip_backward", "volume_up", "volume_down",
}

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("atv-bridge")

# Erreurs après lesquelles on rétablit la connexion et on réessaie une fois.
CONNECTION_ERRORS = (exceptions.ConnectionLostError, exceptions.ConnectionFailedError, OSError, asyncio.TimeoutError)


def is_authorized(request: web.Request) -> bool:
    return hmac.compare_digest(request.headers.get("Authorization", ""), f"Bearer {API_TOKEN}")


class Connection(DeviceListener):
    """Connexion persistante à l'Apple TV, pour que la télécommande réagisse vite."""

    def __init__(self) -> None:
        self.atv = None
        # Une seule commande à la fois vers l'Apple TV.
        self.lock = asyncio.Lock()

    async def _connect(self):
        loop = asyncio.get_running_loop()
        storage = FileStorage(STORAGE_PATH, loop)
        await storage.load()
        configs = await pyatv.scan(loop, hosts=[ATV_HOST], timeout=5, storage=storage)
        if not configs:
            raise web.HTTPServiceUnavailable(text="Apple TV introuvable sur le réseau")
        atv = await pyatv.connect(configs[0], loop, storage=storage)
        atv.listener = self
        log.info("Connecté à l'Apple TV")
        return atv

    async def reset(self) -> None:
        atv, self.atv = self.atv, None
        if atv is not None:
            pending = atv.close()
            if pending:
                await asyncio.gather(*pending, return_exceptions=True)

    async def run(self, action):
        """Exécute `action(atv)`, en rétablissant la connexion une fois si elle a été perdue."""
        async with self.lock:
            for attempt in (1, 2):
                if self.atv is None:
                    self.atv = await self._connect()
                try:
                    return await action(self.atv)
                except CONNECTION_ERRORS:
                    log.warning("Connexion perdue, nouvelle tentative" if attempt == 1 else "Échec après reconnexion")
                    await self.reset()
                    if attempt == 2:
                        raise web.HTTPServiceUnavailable(text="Connexion à l'Apple TV impossible")

    # DeviceListener
    def connection_lost(self, exception: Exception) -> None:
        log.warning("Connexion à l'Apple TV perdue : %s", exception)
        self.atv = None

    def connection_closed(self) -> None:
        self.atv = None


connection = Connection()


async def status(request: web.Request) -> web.Response:
    if not is_authorized(request):
        raise web.HTTPUnauthorized()

    async def action(atv):
        return {
            "name": atv.device_info.raw_model or "Apple TV",
            "power": atv.power.power_state.name,
            "canLaunchApps": atv.features.in_state(FeatureState.Available, FeatureName.LaunchApp),
        }

    return web.json_response(await connection.run(action))


async def play(request: web.Request) -> web.Response:
    if not is_authorized(request):
        raise web.HTTPUnauthorized()
    body = await request.json()
    url = str(body.get("url", ""))
    if not url.startswith(ALLOWED_PREFIXES):
        raise web.HTTPBadRequest(text="Seuls les liens infuse:// sont acceptés")

    async def action(atv):
        # Réveiller l'Apple TV allume aussi le téléviseur via HDMI-CEC.
        if atv.features.in_state(FeatureState.Available, FeatureName.TurnOn) and atv.power.power_state != PowerState.On:
            log.info("Réveil de l'Apple TV")
            # Companion ne sait pas attendre le changement d'état (await_new_state) : on surveille nous-mêmes.
            await atv.power.turn_on()
            for _ in range(20):
                if atv.power.power_state == PowerState.On:
                    break
                await asyncio.sleep(0.5)
            log.info("État après réveil : %s", atv.power.power_state.name)
            # Laisse le temps à l'interface de tvOS de s'afficher avant d'ouvrir Infuse.
            await asyncio.sleep(2)
        log.info("Ouverture du lien Infuse")
        await atv.apps.launch_app(url)

    await connection.run(action)
    return web.json_response({"ok": True})


async def remote(request: web.Request) -> web.Response:
    if not is_authorized(request):
        raise web.HTTPUnauthorized()
    body = await request.json()
    command = str(body.get("command", ""))
    if command not in REMOTE_COMMANDS:
        raise web.HTTPBadRequest(text="Commande inconnue")

    async def action(atv):
        # Le volume passe par atv.audio (les méthodes de remote_control sont dépréciées).
        target = atv.audio if command.startswith("volume_") else atv.remote_control
        await getattr(target, command)()

    try:
        await connection.run(action)
    except exceptions.NotSupportedError:
        # Par ex. avance/recul quand aucune lecture n'est en cours.
        raise web.HTTPConflict(text="Commande indisponible pour le moment")
    return web.json_response({"ok": True})


def read_meminfo() -> dict:
    """Valeurs de /proc/meminfo, en octets. /proc/meminfo n'est pas isolé par Docker : c'est celui de l'hôte."""
    values = {}
    with open("/proc/meminfo") as file:
        for line in file:
            key, _, rest = line.partition(":")
            parts = rest.split()
            if parts:
                values[key] = int(parts[0]) * 1024
    return values


async def system(request: web.Request) -> web.Response:
    if not is_authorized(request):
        raise web.HTTPUnauthorized()
    memory = read_meminfo()
    with open("/proc/uptime") as file:
        uptime = float(file.read().split()[0])
    return web.json_response({
        "memoryTotal": memory["MemTotal"],
        # « Disponible » tient compte du cache, que le noyau libère à la demande.
        "memoryAvailable": memory.get("MemAvailable", memory["MemFree"]),
        "swapTotal": memory.get("SwapTotal", 0),
        "swapFree": memory.get("SwapFree", 0),
        "load": list(os.getloadavg()),
        "cpuCount": os.cpu_count() or 1,
        "uptime": uptime,
    })


async def stage_package(request: web.Request) -> web.Response:
    """Télécharge un .pkg depuis une version GitHub d aldostools et renvoie son adresse locale."""
    if not is_authorized(request):
        raise web.HTTPUnauthorized()
    if not LAN_BASE_URL:
        raise web.HTTPServiceUnavailable(text="LAN_BASE_URL n est pas configuré")
    body = await request.json()
    url = str(body.get("url", ""))
    parsed = urlparse(url)
    name = os.path.basename(parsed.path)
    if parsed.scheme != "https" or parsed.netloc != "github.com" or not parsed.path.startswith(ALLOWED_PACKAGE_PREFIX) \
            or "/releases/download/" not in parsed.path or not PACKAGE_NAME.match(name):
        raise web.HTTPBadRequest(text="Seuls les .pkg des versions GitHub d aldostools sont acceptés")

    os.makedirs(PACKAGES_DIR, exist_ok=True)
    # Un seul paquet à la fois : on retire les anciens.
    for old in os.listdir(PACKAGES_DIR):
        os.remove(os.path.join(PACKAGES_DIR, old))
    destination = os.path.join(PACKAGES_DIR, name)
    size = 0
    timeout = aiohttp.ClientTimeout(total=600)
    async with aiohttp.ClientSession(timeout=timeout) as session:
        async with session.get(url) as response:
            if response.status != 200:
                raise web.HTTPBadGateway(text=f"GitHub a répondu {response.status}")
            with open(destination + ".part", "wb") as file:
                async for chunk in response.content.iter_chunked(1 << 20):
                    size += len(chunk)
                    if size > MAX_PACKAGE_SIZE:
                        raise web.HTTPRequestEntityTooLarge(max_size=MAX_PACKAGE_SIZE, actual_size=size)
                    file.write(chunk)
    os.replace(destination + ".part", destination)
    log.info("Paquet préparé pour la PS3 : %s (%d octets)", name, size)
    return web.json_response({"url": f"{LAN_BASE_URL}/ps3pkgs/{name}", "size": size})


async def serve_package(request: web.Request) -> web.StreamResponse:
    """Sert le paquet préparé à la PS3 (webMAN n envoie pas de jeton).
    Le relais n est joignable de l extérieur que par Caddy, avec le certificat client."""
    name = request.match_info["name"]
    path = os.path.join(PACKAGES_DIR, name)
    if not PACKAGE_NAME.match(name) or not os.path.isfile(path):
        raise web.HTTPNotFound()
    return web.FileResponse(path)


async def wake(request: web.Request) -> web.Response:
    """Envoie le paquet magique Wake-on-LAN à une adresse MAC, en diffusion sur le réseau local."""
    if not is_authorized(request):
        raise web.HTTPUnauthorized()
    body = await request.json()
    mac = str(body.get("mac", ""))
    if not MAC_ADDRESS.match(mac):
        raise web.HTTPBadRequest(text="Adresse MAC invalide")
    packet = b"\xff" * 6 + bytes.fromhex(re.sub(r"[:-]", "", mac)) * 16
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        for _ in range(3):
            for address in WOL_BROADCASTS:
                for port in (9, 7):
                    sock.sendto(packet, (address, port))
    log.info("Wake-on-LAN envoyé à %s", mac)
    return web.json_response({"ok": True})


def query_playstation(host: str, port: int) -> dict:
    """Découverte Remote Play : 200 = allumée, 620 = en repos, pas de réponse = éteinte ou injoignable."""
    version = "00030010" if port == 9302 else "00020020"
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(2)
        sock.sendto(f"SRCH * HTTP/1.1\ndevice-discovery-protocol-version:{version}\n".encode(), (host, port))
        try:
            data, _ = sock.recvfrom(2048)
        except socket.timeout:
            return {"state": "off"}
    lines = data.decode(errors="replace").splitlines()
    fields = dict(line.split(":", 1) for line in lines[1:] if ":" in line)
    code = lines[0].split(" ")[1] if lines and len(lines[0].split(" ")) > 1 else ""
    return {
        "state": {"200": "on", "620": "standby"}.get(code, "unknown"),
        "name": fields.get("host-name"),
        "type": fields.get("host-type"),
        "systemVersion": fields.get("system-version"),
    }


async def playstation_status(request: web.Request) -> web.Response:
    if not is_authorized(request):
        raise web.HTTPUnauthorized()
    host = request.query.get("host", "")
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        raise web.HTTPBadRequest(text="Adresse IP invalide")
    # Uniquement des consoles du réseau local.
    if not address.is_private:
        raise web.HTTPBadRequest(text="Seules les adresses du réseau local sont acceptées")
    port = 987 if request.query.get("model") == "ps4" else 9302
    result = await asyncio.get_running_loop().run_in_executor(None, query_playstation, host, port)
    return web.json_response(result)


PS4_FTP_PORT = 2121
PS4_APPS_DIR = "/user/app"
PS4_META_DIR = "/system_data/priv/appmeta"
PS4_ICON_DIR = "/user/appmeta"


def parse_sfo(data: bytes) -> dict:
    """Lit un param.sfo : table de clés puis table de données, décrites par l'en-tête."""
    if data[:4] != b"\x00PSF":
        raise ValueError("param.sfo invalide")
    key_table, data_table, count = struct.unpack_from("<III", data, 8)
    values = {}
    for index in range(count):
        key_offset, fmt, length, _max, data_offset = struct.unpack_from("<HHIII", data, 0x14 + index * 16)
        start = key_table + key_offset
        key = data[start:data.index(b"\x00", start)].decode()
        raw = data[data_table + data_offset:data_table + data_offset + length]
        # 0x0204 : chaîne terminée par un zéro ; sinon entier 32 bits.
        values[key] = raw.split(b"\x00")[0].decode("utf-8", "replace") if fmt == 0x0204 else int.from_bytes(raw[:4], "little")
    return values


def ps4_connect(host: str) -> FTP:
    ftp = FTP()
    ftp.connect(host, PS4_FTP_PORT, timeout=10)
    ftp.login()
    return ftp


def ps4_games(host: str) -> list:
    """Jeux installés : les identifiants viennent de /user/app, les titres des param.sfo."""
    ftp = ps4_connect(host)
    try:
        games = []
        for title_id in sorted(ftp.nlst(PS4_APPS_DIR)):
            title_id = title_id.rsplit("/", 1)[-1]
            buffer = io.BytesIO()
            try:
                ftp.retrbinary(f"RETR {PS4_META_DIR}/{title_id}/param.sfo", buffer.write)
                values = parse_sfo(buffer.getvalue())
            except Exception:
                log.warning("param.sfo illisible pour %s", title_id)
                continue
            category = values.get("CATEGORY", "")
            games.append({
                "title_id": title_id,
                "title_name": values.get("TITLE") or title_id,
                "version": values.get("APP_VER") or None,
                # "gd"/"gp" : jeu et sa mise à jour ; "gde" et le reste : applications.
                "is_homebrew": str(category) not in ("gd", "gp"),
            })
        return games
    finally:
        ftp.close()


def ps4_icon(host: str, title_id: str) -> bytes:
    ftp = ps4_connect(host)
    try:
        buffer = io.BytesIO()
        ftp.retrbinary(f"RETR {PS4_ICON_DIR}/{title_id}/icon0.png", buffer.write)
        return buffer.getvalue()
    finally:
        ftp.close()


def ps4_host(request: web.Request) -> str:
    """Valide l'adresse de la console : réseau local uniquement."""
    host = request.query.get("host", "")
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        raise web.HTTPBadRequest(text="Adresse IP invalide")
    if not address.is_private:
        raise web.HTTPBadRequest(text="Seules les adresses du réseau local sont acceptées")
    return host


async def ps4_games_handler(request: web.Request) -> web.Response:
    if not is_authorized(request):
        raise web.HTTPUnauthorized()
    host = ps4_host(request)
    try:
        games = await asyncio.get_running_loop().run_in_executor(None, ps4_games, host)
    except OSError as error:
        raise web.HTTPServiceUnavailable(text=f"FTP injoignable : {error}")
    return web.json_response({"games": games})


async def ps4_icon_handler(request: web.Request) -> web.Response:
    # Jeton accepté aussi en paramètre : AsyncImage ne peut pas poser d'en-tête.
    if not is_authorized(request) and not hmac.compare_digest(request.query.get("token", ""), API_TOKEN):
        raise web.HTTPUnauthorized()
    host = ps4_host(request)
    title_id = request.query.get("title_id", "")
    if not re.fullmatch(r"[A-Z]{4}[0-9]{5}", title_id):
        raise web.HTTPBadRequest(text="Identifiant de jeu invalide")
    try:
        data = await asyncio.get_running_loop().run_in_executor(None, ps4_icon, host, title_id)
    except OSError as error:
        raise web.HTTPServiceUnavailable(text=f"FTP injoignable : {error}")
    return web.Response(body=data, content_type="image/png",
                        headers={"Cache-Control": "max-age=86400"})


async def health(_: web.Request) -> web.Response:
    return web.json_response({"ok": True})


async def on_cleanup(_: web.Application) -> None:
    await connection.reset()


app = web.Application()
app.add_routes([
    web.get("/health", health),
    web.get("/status", status),
    web.post("/play", play),
    web.post("/remote", remote),
    web.get("/system", system),
    web.post("/ps3/stage", stage_package),
    web.post("/wake", wake),
    web.get("/playstation/status", playstation_status),
    web.get("/ps4/games", ps4_games_handler),
    web.get("/ps4/icon", ps4_icon_handler),
    web.get("/ps3pkgs/{name}", serve_package),
])
app.on_cleanup.append(on_cleanup)

if __name__ == "__main__":
    web.run_app(app, port=PORT)
