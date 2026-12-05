# Minecraft (itzg) + lazymc, qui réveille le serveur à la connexion et l'arrête quand il est vide
# java17 pour la 1.20.1 ; un pack en 1.21 demandera java21 (MC_JAVA dans le .env)
ARG JAVA=java17
FROM itzg/minecraft-server:${JAVA}

ARG LAZYMC=0.2.11
ADD https://github.com/timvisee/lazymc/releases/download/v${LAZYMC}/lazymc-v${LAZYMC}-linux-x64 /usr/local/bin/lazymc
RUN echo "9332f3d39fc030cc38e95f636d901404dc1c0cbf41df809692f3951858d03606  /usr/local/bin/lazymc" | sha256sum -c - \
 && chmod 755 /usr/local/bin/lazymc

COPY lazymc-runner /usr/local/bin/lazymc-runner
COPY lazymc.toml /etc/lazymc.toml
# au cas où Git sous Windows aurait mis des CRLF ; droits refaits, ceux du NAS ne suivent pas
RUN sed -i 's/\r$//' /usr/local/bin/lazymc-runner /etc/lazymc.toml \
 && chmod 755 /usr/local/bin/lazymc-runner \
 && chmod 644 /etc/lazymc.toml
