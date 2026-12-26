FROM node:22.13.0-bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /bench
COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts --no-audit --no-fund
RUN mkdir /run/media && chown nobody:nogroup /run/media
COPY classifier.mjs service.mjs sampling.mjs worker.mjs ./
USER nobody
ENTRYPOINT ["node", "service.mjs"]
