ARG BASE_IMAGE=ubuntu:24.04
FROM ${BASE_IMAGE}

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update

RUN apt-get install -y --no-install-recommends \
    ca-certificates \
    curl

RUN apt-get install -y --no-install-recommends git

RUN apt-get install -y --no-install-recommends build-essential

RUN apt-get install -y --no-install-recommends python3

RUN rm -rf /var/lib/apt/lists/*

# Install the native MoonBit toolchain into the image. The repository is
# mounted read-only by the CI workflow and copied to /work inside the
# container, so root-owned test artifacts never leak back to the runner.
RUN curl -fsSL https://cli.moonbitlang.com/install/unix.sh -o /tmp/moon-install.sh

RUN bash /tmp/moon-install.sh

ENV PATH="/root/.moon/bin:${PATH}"

RUN moon version --all

WORKDIR /work
