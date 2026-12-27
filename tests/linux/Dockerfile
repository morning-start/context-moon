FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       build-essential \
       ca-certificates \
       curl \
       git \
       python3 \
    && rm -rf /var/lib/apt/lists/*

# Install the native MoonBit toolchain into the image. The repository is
# mounted read-only by the CI workflow and copied to /work inside the
# container, so root-owned test artifacts never leak back to the runner.
RUN curl -fsSL https://cli.moonbitlang.com/install/unix.sh | bash
ENV PATH="/root/.moon/bin:${PATH}"

WORKDIR /work
