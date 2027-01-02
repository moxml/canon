# syntax=docker/dockerfile:1

# canon image (moxml/canon#483): the canon CLI and the `canon serve`
# HTTP service.
#
# Build from a git clone of the repository — the gemspec reads the
# tracked file list with `git ls-files`, so the build context must
# include .git:
#
#   docker build -t canon:latest .
#
# Run the HTTP service (default CMD):
#
#   docker run --rm -p 4567:4567 canon:latest
#   curl http://127.0.0.1:4567/health
#
# Run the CLI against files in the current directory:
#
#   docker run --rm -v "$PWD:/work" -w /work canon:latest diff a.xml b.xml
#   docker run --rm canon:latest --help

FROM ruby:4.1-slim AS build

RUN apt-get update \
    && apt-get install -y --no-install-recommends git ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
COPY . .
RUN git config --global --add safe.directory /src \
    && gem build canon.gemspec \
    && mv canon-*.gem /tmp/canon.gem

FROM ruby:4.1-slim

LABEL org.opencontainers.image.title="canon" \
      org.opencontainers.image.description="Canonicalization, semantic comparison, merge and digest for XML, HTML, JSON and YAML" \
      org.opencontainers.image.source="https://github.com/moxml/canon" \
      org.opencontainers.image.licenses="BSD-2-Clause"

COPY --from=build /tmp/canon.gem /tmp/canon.gem
# ffi ships no prebuilt binary for every Ruby ABI: on a new Ruby it builds
# from source, needing a C toolchain and libffi headers. The runtime keeps
# libffi; only the compiler packages are purged after install.
RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential libffi-dev \
    && gem install /tmp/canon.gem --no-document \
    && rm -f /tmp/canon.gem \
    && apt-get purge -y --auto-remove build-essential \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --create-home --shell /usr/sbin/nologin canon

USER canon

EXPOSE 4567

ENTRYPOINT ["canon"]
CMD ["serve", "--host", "0.0.0.0", "--port", "4567"]
