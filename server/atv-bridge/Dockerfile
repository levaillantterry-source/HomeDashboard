FROM python:3.13-slim
# srptools 2.x a changé l'API de SRPClientSession et casse l'association Companion de pyatv 0.18
RUN pip install --no-cache-dir --root-user-action=ignore "pyatv==0.18.*" "srptools<2"
WORKDIR /app
COPY bridge.py .
CMD ["python", "bridge.py"]
