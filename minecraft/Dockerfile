# Minecraft (itzg) + lazymc, qui réveille le serveur à la connexion et l'arrête quand il est vide

# java17 pour la 1.20.1 ; un pack en 1.21 demandera java21 (MC_JAVA dans le .env)
ARG JAVA=java17

# lazymc compilé en statique (musl) : le binaire officiel veut une glibc 2.34,
# l'image java17 d'itzg (Ubuntu 20.04) n'a que la 2.31
FROM rust:1-alpine AS lazymc
RUN apk add --no-cache musl-dev git
# v0.2.10, épinglée sur son commit : la 0.2.11 ne sait plus lire le statut
# d'un serveur d'avant la 1.20.3 et le croit en démarrage pour toujours
RUN cargo install --locked --no-default-features --root /out \
    --git https://github.com/timvisee/lazymc --rev e54025f02f105930defe9035244d4bac6f05d072 lazymc

FROM itzg/minecraft-server:${JAVA}

COPY --from=lazymc /out/bin/lazymc /usr/local/bin/lazymc
COPY lazymc-runner /usr/local/bin/lazymc-runner
COPY lazymc.toml /etc/lazymc.toml
# au cas où Git sous Windows aurait mis des CRLF ; droits refaits, ceux du NAS ne suivent pas
RUN sed -i 's/\r$//' /usr/local/bin/lazymc-runner /etc/lazymc.toml \
 && chmod 755 /usr/local/bin/lazymc /usr/local/bin/lazymc-runner \
 && chmod 644 /etc/lazymc.toml
