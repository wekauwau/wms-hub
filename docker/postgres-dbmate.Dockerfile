FROM postgres:19

ARG TARGETARCH
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates curl \
  && case "${TARGETARCH}" in \
       amd64) DBMATE_ARCH="amd64" ;; \
       arm64) DBMATE_ARCH="arm64" ;; \
       *) echo "Unsupported arch: ${TARGETARCH}" >&2; exit 1 ;; \
     esac \
  && curl -fsSL -o /usr/local/bin/dbmate \
       "https://github.com/amacneil/dbmate/releases/latest/download/dbmate-linux-${DBMATE_ARCH}" \
  && chmod +x /usr/local/bin/dbmate \
  && apt-get purge -y --auto-remove curl \
  && rm -rf /var/lib/apt/lists/*
