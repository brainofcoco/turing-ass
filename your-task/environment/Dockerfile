FROM python:3.11-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /workspace

RUN apt-get update && apt-get install -y --no-install-recommends \
        git \
        curl \
        ca-certificates \
        build-essential \
    && rm -rf /var/lib/apt/lists/*

# Clone the httpx source tree at the 0.27.0 tag into /testbed.
# Strip .git so the agent sees a clean source tree rather than a repo,
# matching the pattern used by other SwarmBench SWE tasks.
RUN git clone --depth 1 --branch 0.27.0 https://github.com/encode/httpx.git /testbed \
    && rm -rf /testbed/.git

# Install httpx's documented dev dependencies so an agent that wants to
# experiment with imports / static analysis has them available.
# The verifier itself does NOT import httpx — it only parses sources via ast.
RUN pip install --upgrade pip \
    && pip install \
        "httpx==0.27.0" \
        "anyio>=4.0" \
        "certifi" \
        "h11>=0.13,<0.15" \
        "idna" \
        "sniffio"

# /logs is the Harbor-managed scratch / artefact directory. Pre-create the
# subdirectories the instruction and verifier expect so the agent and the
# verifier never have to mkdir under different permissions.
RUN mkdir -p /logs/agent /logs/verifier

WORKDIR /testbed
