FROM python:3.12-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
      git gcc g++ libssl-dev curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# Build the zsign signing engine (pinned commit, MIT license).
RUN git clone https://github.com/zhlynn/zsign.git /tmp/zsign \
    && cd /tmp/zsign \
    && git checkout 9299685bab7ef99827e06e5dfda93af747386590 \
    && mkdir -p /tmp/zobj \
    && for f in src/third-party/zlib/*.c src/third-party/minizip/ioapi.c \
                src/third-party/minizip/zip.c src/third-party/minizip/unzip.c; do \
         gcc -O2 -I src/third-party/zlib -I src/third-party/minizip \
             -c "$f" -o "/tmp/zobj/$(basename "$f").o"; \
       done \
    && g++ -std=c++17 -O2 -I src -I src/common \
         -I src/third-party/zlib -I src/third-party/minizip \
         src/*.cpp src/common/*.cpp /tmp/zobj/*.o -lcrypto -o /app/zsign \
    && rm -rf /tmp/zsign /tmp/zobj

# Container IPA to sign & install (latest GitHub release of this repo).
ARG CONTAINER_IPA_URL=https://github.com/hanbaba1/HSigner/releases/latest/download/HSigner.ipa
RUN curl -fL --retry 3 -o /app/HSigner.ipa "$CONTAINER_IPA_URL" && ls -lh /app/HSigner.ipa

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY server.py .

ENV PORT=8080
CMD ["sh", "-c", "gunicorn -b 0.0.0.0:$PORT -w 1 --threads 4 --timeout 600 server:app"]
