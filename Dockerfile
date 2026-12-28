# HRIS — Dockerfile multi-stage untuk Elixir release (Sprint 8).
# BELUM pernah di-build: VM pengembangan tidak punya Docker.
# Sintaks mengikuti pola `mix phx.gen.release --docker` Phoenix 1.8;
# verifikasi build pertama dilakukan saat deploy (docs/deploy.md).

# OTP 27.3.4.21 = rilis terpatch CVE-2026-129343 (public_key name
# constraints, kritis); OTP 25 lama tidak lagi menerima patch keamanan.
# Image hexpm mencantumkan versi OTP persis di tag, jadi patch-nya
# terverifikasi dari nama image, bukan sekadar major OTP.
ARG ELIXIR_VERSION=1.18.6
ARG OTP_VERSION=27.3.4.21
ARG DEBIAN_VERSION=bookworm-20261218-slim
ARG RUNNER_DEBIAN_VERSION=bookworm-slim

# ---- Stage build ----
FROM hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION} AS builder

# ca-certificates eksplisit: installer tailwind/esbuild memverifikasi TLS
# memakai CA store OS (:public_key.cacerts_get/0), jangan bergantung
# pada dependensi transitif git.
RUN apt-get update -y \
  && apt-get install -y --no-install-recommends build-essential git ca-certificates \
  && apt-get clean \
  && rm -f /var/lib/apt/lists/*_*

WORKDIR /app

RUN mix local.hex --force && mix local.rebar --force

ENV MIX_ENV=prod

# Dependensi dulu supaya layer cache tidak jebol saat kode berubah.
COPY mix.exs mix.lock ./
RUN mix deps.get --only prod
RUN mkdir config
COPY config/config.exs config/prod.exs config/
RUN mix deps.compile

# runtime.exs dibaca release saat boot (DATABASE_URL, SECRET_KEY_BASE,
# PHX_HOST); tanpa ini Repo tidak punya konfigurasi database sama sekali.
COPY config/runtime.exs config/

COPY priv priv
COPY lib lib
COPY assets assets
COPY rel rel

# Overlay bin/server + bin/migrate harus executable di release;
# mode file bisa hilang saat checkout dari snapshot push.
RUN chmod +x rel/overlays/bin/server rel/overlays/bin/migrate

# Ikon PWA/favicon tidak disimpan sebagai biner di repo; generate dari
# kode teks sebelum assets.deploy mendigest priv/static.
RUN elixir priv/scripts/generate_icons.exs

# Aset (tailwind/esbuild diunduh saat build) lalu compile + release.
RUN mix assets.setup
RUN mix compile
RUN mix assets.deploy
RUN mix release

# ---- Stage runtime ----
FROM debian:${RUNNER_DEBIAN_VERSION} AS runner

RUN apt-get update -y \
  && apt-get install -y --no-install-recommends \
       libstdc++6 openssl libncurses6 locales ca-certificates \
  && apt-get clean \
  && rm -f /var/lib/apt/lists/*_*

# Locale UTF-8 supaya nama karyawan beraksen tidak rusak.
RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen
ENV LANG=en_US.UTF-8 LANGUAGE=en_US:en LC_ALL=en_US.UTF-8

WORKDIR /app
RUN chown nobody /app

ENV MIX_ENV=prod PHX_SERVER=true PORT=4000

COPY --from=builder --chown=nobody:root /app/_build/prod/rel/hris ./

RUN chmod +x /app/bin/server /app/bin/migrate

USER nobody

CMD ["/app/bin/server"]
