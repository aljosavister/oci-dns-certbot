FROM python:3.12-slim

ENV PIP_NO_CACHE_DIR=1

# Keep the package versions diagnosed on registry.acroni.si reproducible.
# dns-lexicon 3.25.2 is patched at runtime below for OCI pagination.
RUN apt-get update \
    && apt-get install -y --no-install-recommends gcc libffi-dev libssl-dev \
    && pip install 'certbot==5.8.0' 'dns-lexicon[oci]==3.25.2' 'oci==2.185.1' \
    && apt-get purge -y gcc \
    && apt-get autoremove -y \
    && rm -rf /var/lib/apt/lists/*

COPY hooks /opt/certbot/hooks
COPY entrypoint.sh /opt/certbot/entrypoint.sh
COPY oci_lexicon_pagination_patch.py /opt/certbot/oci_lexicon_pagination_patch.py
COPY sitecustomize.py /opt/certbot/sitecustomize.py

RUN chmod +x /opt/certbot/entrypoint.sh /opt/certbot/hooks/*.sh

ENV PYTHONPATH=/opt/certbot

VOLUME ["/etc/letsencrypt", "/var/lib/letsencrypt", "/var/log/letsencrypt", "/export", "/secrets"]

ENTRYPOINT ["/opt/certbot/entrypoint.sh"]
