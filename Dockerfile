# Multi-stage build:
# - Builder: compiles the Rust binary (keeps build tools out of runtime image)
# - Runtime: distroless (no shell) to minimize attack surface

FROM rust:latest AS builder

# Build dependencies for crates that may require native libs (e.g., OpenSSL).
# This stays ONLY in the builder image.
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates pkg-config libssl-dev \
  && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# --------
# Build caching:
# Copy only manifest first to maximize layer reuse for dependency builds.
# If Cargo.lock is not in the repo, we generate it in the image for reproducible-ish builds.
# --------
COPY Cargo.toml ./

# Dummy source to compile dependencies without copying the full source yet.
RUN mkdir -p src \
  && printf '%s\n' 'fn main() {}' > src/main.rs

# Lockfile generation requires at least one target (src/main.rs or src/lib.rs).
RUN cargo generate-lockfile

RUN cargo build --release --locked

# Now copy the real source and build the actual binary.
COPY src ./src

# If you have other runtime-required files in the Rust build (e.g., build.rs, assets),
# add them explicitly here. We intentionally do NOT copy secrets like .env.
RUN cargo build --release --locked

# Prepare runtime filesystem contents (distroless has no shell, so create dirs here).
# The app writes logs to relative path "logs/..." so we pre-create /app/logs as nonroot-owned.
RUN mkdir -p /out/logs \
  && cp /app/target/release/hyperliquid-trading-bot /out/hyperliquid-trading-bot

# --------
# Runtime image (distroless):
# - No shell, fewer packages -> smaller image and reduced attack surface
# - Must NOT run as root -> use distroless "nonroot" user
# - Copy ONLY the compiled binary into runtime
# --------
FROM gcr.io/distroless/cc-debian12

WORKDIR /app

# Copy only the compiled binary + required runtime dirs (e.g., logs/), owned by nonroot.
COPY --from=builder --chown=nonroot:nonroot /out/ /app/

# The bot exposes a WebSocket status server (default 9000). EXPOSE is documentation only.
EXPOSE 9000

# NEVER bake secrets into the image. Inject at runtime:
# - docker run -e WALLET_PRIVATE_KEY=... -e SERVICE_ADDRESS=... ...
USER nonroot:nonroot

ENTRYPOINT ["/app/hyperliquid-trading-bot"]
