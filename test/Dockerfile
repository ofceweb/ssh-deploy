# Serveur SSH de test : Debian, bash et outils GNU, comme l'hébergement OVH.
FROM debian:12-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends openssh-server rsync \
 && rm -rf /var/lib/apt/lists/* \
 && useradd -m -s /bin/bash deploy \
 && mkdir -p /run/sshd \
 && ssh-keygen -A
COPY entrypoint.sh /entrypoint.sh
EXPOSE 22
CMD ["/entrypoint.sh"]
