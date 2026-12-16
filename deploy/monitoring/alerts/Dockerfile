FROM python:3.13-alpine@sha256:8451adc2cf05f2fb0c76ef80e3a9f9b6866b1d20137f6d39e9dc955c41cb7f56
RUN apk add --no-cache curl
WORKDIR /app
COPY agent.py notify.py probe.py ./
USER 10001:10001
ENTRYPOINT ["python3", "-B", "agent.py", "/run/secrets/watch"]
