# Chausima Design Remix: one job's walled-off workspace. Craft Anything (MIT/Apache, by the ArtCraft team) with a
# browser for studying websites and Node for web builds. Runs as an ordinary user; the job gets /work only.
FROM debian:bookworm-slim
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl chromium fonts-dejavu-core nodejs npm git unzip \
 && rm -rf /var/lib/apt/lists/*
COPY craft-anything.deb /tmp/craft-anything.deb
RUN apt-get update \
 && apt-get install -y --no-install-recommends /tmp/craft-anything.deb \
 && rm -rf /var/lib/apt/lists/* /tmp/craft-anything.deb \
 && command -v craft-anything-cli
# Chromium can't use its own sandbox inside a container that has no special rights; the container is the wall.
COPY chromium-wrapper /usr/local/bin/chromium
RUN chmod 755 /usr/local/bin/chromium \
 && ln -s /usr/local/bin/chromium /usr/local/bin/chromium-browser \
 && ln -s /usr/local/bin/chromium /usr/local/bin/google-chrome \
 && useradd -u 10077 -m -s /bin/sh remix
ENV PATH=/usr/local/bin:/usr/bin:/bin NPM_CONFIG_UPDATE_NOTIFIER=false NPM_CONFIG_FUND=false
USER 10077
WORKDIR /work
