FROM ghcr.io/actions/actions-runner:2.339.1@sha256:f27b6b17cac3d21c17d5c04f785d5230fae2f5d728c1aecb2038bbcf2ad3eae7
LABEL org.opencontainers.image.source="https://github.com/jfreeland/flux" \
    org.opencontainers.image.version="2.339.1"

# Samara is amd64. Install build dependencies here so the job runs unprivileged.
USER root
RUN set -eu; \
    rm -f /etc/apt/sources.list.d/*git-core*; \
    apt-get update; \
    apt-get install -y --no-install-recommends poppler-utils xz-utils zstd; \
    rm -rf /var/lib/apt/lists/*; \
    curl --fail --silent --show-error --location --retry 3 \
        https://github.com/cli/cli/releases/download/v2.108.0/gh_2.108.0_linux_amd64.tar.gz -o /tmp/gh.tgz; \
    echo '09e70fd99387e52be0194131aafbac111d3404970ccc0a936f77654bba5f691e  /tmp/gh.tgz' | sha256sum -c -; \
    tar -xzf /tmp/gh.tgz --strip-components=2 -C /usr/local/bin gh_2.108.0_linux_amd64/bin/gh; \
    rm /tmp/gh.tgz; \
    usermod -G '' runner; \
    rm -f /usr/bin/sudo /usr/bin/docker /usr/bin/dockerd /usr/local/lib/docker/cli-plugins/docker-buildx

USER 1001:1001
RUN gh --version && pdftotext -v && git --version && /home/runner/bin/Runner.Listener --version && rm -rf _diag
