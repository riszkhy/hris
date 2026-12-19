import Config

# Lingkungan aktif untuk pagar pengaman produksi (mis. banner/log
# penyimpanan selfie belum dikonfigurasi).
config :hris, :env, config_env()

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/hris start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
# Absensi (FR-03): area pabrik untuk validasi GPS. Koordinat/radius
# masih TBD (OI-11); isi ketiga env ini sebelum go-live. Tanpa ini,
# GPS dicatat sebagai not_configured dan HR melihat peringatan.
factory_lat = System.get_env("FACTORY_LAT")
factory_lng = System.get_env("FACTORY_LNG")
factory_radius = System.get_env("FACTORY_RADIUS_M")

if factory_lat && factory_lng && factory_radius do
  config :hris, :factory,
    lat: factory_lat |> Float.parse() |> elem(0),
    lng: factory_lng |> Float.parse() |> elem(0),
    radius_m: factory_radius |> Float.parse() |> elem(0)
end

# Selfie check-in (FR-03): SELFIE_STORAGE_ADAPTER=local (dev/test saja)
# atau s3 (produksi, object storage S3-compatible; provider diputuskan
# IDCloudHost IS3 19 Des 2026, bucket privat, uji nyata menunggu secret).
# S3_ADDRESSING_STYLE=path (default) atau virtual bila provider menolak
# path-style. Tanpa SELFIE_STORAGE_ADAPTER di produksi, adapter lokal
# dev/test tetap aktif TAPI banner Absensi HR + log boot memperingatkan
# (pagar pengaman, check-in tidak diblokir).
addressing_style =
  case System.get_env("S3_ADDRESSING_STYLE") do
    nil -> "path"
    style when style in ["path", "virtual"] -> style
    other -> raise "S3_ADDRESSING_STYLE harus path atau virtual, bukan: #{inspect(other)}"
  end

case System.get_env("SELFIE_STORAGE_ADAPTER") do
  "s3" ->
    config :hris, :selfie_storage,
      adapter: Hris.Attendance.Storage.S3,
      s3_endpoint: System.get_env("S3_ENDPOINT"),
      s3_bucket: System.get_env("S3_BUCKET"),
      s3_access_key_id: System.get_env("S3_ACCESS_KEY_ID"),
      s3_secret_access_key: System.get_env("S3_SECRET_ACCESS_KEY"),
      s3_region: System.get_env("S3_REGION") || "auto",
      s3_addressing_style: addressing_style

  "local" ->
    config :hris, :selfie_storage,
      adapter: Hris.Attendance.Storage.Local,
      local_dir: System.get_env("SELFIE_LOCAL_DIR") || "priv/uploads/selfies"

  _ ->
    :ok
end

# Lembur (FR-05): batas akumulasi per bulan dalam menit (OI-05 TBD).
# Kosong = belum dikonfigurasi, tidak ada batas yang ditegakkan.
if cap = System.get_env("OVERTIME_MONTHLY_CAP_MINUTES") do
  case Integer.parse(cap) do
    {minutes, ""} when minutes > 0 ->
      config :hris, :overtime, monthly_cap_minutes: minutes

    _ ->
      raise "OVERTIME_MONTHLY_CAP_MINUTES harus bilangan bulat positif (menit)"
  end
end

# Payroll (FR-07): tarif lembur untuk perhitungan slip. Kosong =
# belum dikonfigurasi (OI-06/OI-09): baris lembur terkait ditandai
# incomplete, tidak dibayar diam-diam.
overtime_env =
  [
    rate_per_hour: "OVERTIME_RATE_PER_HOUR",
    flat_rate: "OVERTIME_FLAT_RATE",
    daily_flat_per_hour: "OVERTIME_DAILY_FLAT_PER_HOUR"
  ]
  |> Enum.flat_map(fn {key, env} ->
    case System.get_env(env) do
      nil ->
        []

      value ->
        case Integer.parse(value) do
          {amount, ""} when amount >= 0 -> [{key, amount}]
          _ -> raise "#{env} harus bilangan bulat rupiah >= 0"
        end
    end
  end)

overtime_env =
  case System.get_env("OVERTIME_HOLIDAY_MULTIPLIER") do
    nil ->
      overtime_env

    value ->
      case Float.parse(value) do
        {multiplier, ""} when multiplier > 0 ->
          Keyword.put(overtime_env, :holiday_multiplier, multiplier)

        _ ->
          raise "OVERTIME_HOLIDAY_MULTIPLIER harus angka > 0, mis. 2.0"
      end
  end

if overtime_env != [] do
  config :hris, :overtime, overtime_env
end

# Payroll (FR-07): toggle BPJS probation/kontrak (OI-08) + tarif JKK
# sesuai kelas risiko perusahaan (basis poin, mis. 24 = 0,24%).
payroll_env =
  Enum.flat_map(
    [bpjs_for_probation: "BPJS_FOR_PROBATION", bpjs_for_contract: "BPJS_FOR_CONTRACT"],
    fn {key, env} ->
      case System.get_env(env) do
        nil -> []
        "true" -> [{key, true}]
        "false" -> [{key, false}]
        _ -> raise "#{env} harus true atau false"
      end
    end
  )

if payroll_env != [] do
  config :hris, :payroll, payroll_env
end

if jkk = System.get_env("BPJS_JKK_EMPLOYER_BP") do
  case Integer.parse(jkk) do
    {bp, ""} when bp >= 0 -> config :hris, :payroll, bpjs: %{jkk_employer_bp: bp}
    _ -> raise "BPJS_JKK_EMPLOYER_BP harus bilangan bulat basis poin >= 0"
  end
end

if System.get_env("PHX_SERVER") do
  config :hris, HrisWeb.Endpoint, server: true
end

config :hris, HrisWeb.Endpoint, http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :hris, HrisWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$",
        # Gettext translations
        ~r"priv/gettext/.*\.po$",
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/hris_web/router\.ex$",
        ~r"lib/hris_web/(controllers|live|components)/.*\.(ex|heex)$"
      ]
    ]
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  # Database eksternal (bukan Fly Postgres): URL provider sering
  # membawa ?sslmode=require / ?channel_binding=require yang tidak
  # dipahami Ecto/Postgrex — sslmode tidak menyalakan TLS dan
  # channel_binding bisa membuat Repo gagal start. Buang keduanya
  # dari URL, terjemahkan jadi opsi ssl; DATABASE_SSL (false/true/
  # verify) menang atas petunjuk URL. Lihat Hris.DatabaseSSL.
  {database_url, implied_ssl} = Hris.DatabaseSSL.normalize_url(database_url)

  config :hris,
         Hris.Repo,
         [
           url: database_url,
           # Database eksternal di belakang PgBouncer mode transaksi
           # (port pooler): prepared statement bernama tidak bertahan
           # antar koneksi -> ERROR 26000 "prepared statement
           # ecto_NNNN does not exist" (ketahuan UAT 16 Des 2026 di
           # /hr/karyawan/baru). Unnamed statement aman di pooler.
           prepare: :unnamed,
           pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
           # For machines with several cores, consider starting multiple pools of `pool_size`
           # pool_count: 4,
           socket_options: maybe_ipv6
         ] ++ Hris.DatabaseSSL.options(System.get_env("DATABASE_SSL"), implied_ssl)

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :hris, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :hris, HrisWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :hris, HrisWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :hris, HrisWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # Mailer produksi: Mailgun bila MAILGUN_API_KEY + MAILGUN_DOMAIN
  # terpasang sebagai secret; selain itu Logger supaya registrasi /
  # magic link tidak crash (adapter Local bawaan dev mati di prod
  # karena `config :swoosh, local: false`). Dengan Logger, email
  # konfirmasi hanya tercatat di log server, tidak terkirim —
  # pasang Mailgun (atau adapter lain) sebelum go-live sungguhan.
  if System.get_env("MAILGUN_API_KEY") && System.get_env("MAILGUN_DOMAIN") do
    config :hris, Hris.Mailer,
      adapter: Swoosh.Adapters.Mailgun,
      api_key: System.get_env("MAILGUN_API_KEY"),
      domain: System.get_env("MAILGUN_DOMAIN")
  else
    config :hris, Hris.Mailer, adapter: Swoosh.Adapters.Logger
  end
end
