defmodule Hris.DatabaseSSL do
  @moduledoc """
  Parses database SSL settings into Repo options for the external
  PostgreSQL provider (deploy pertama, 15 Des 2026).

  The production database is NOT on Fly.io (keputusan Riszkhy), so it
  is reached over the public network. Two traps with a provider URL
  pasted as-is into `DATABASE_URL`:

    * `?sslmode=require` does NOT turn TLS on in Ecto/Postgrex — the
      parameter is passed through as an unknown option, so the
      connection would silently stay unencrypted (or be refused).
    * `?channel_binding=require` (default in some providers' URLs)
      is likewise an unknown option for Postgrex and can make the
      Repo refuse to start.

  `normalize_url/1` therefore strips `sslmode`, `channel_binding`
  and `ssl` from the URL query and reports the SSL mode they imply.
  `options/2` then resolves the effective mode:

    * `DATABASE_SSL` env wins when set: `"false"`/`"0"` — no SSL;
      `"true"`/`"1"` — TLS without certificate verification
      (`verify: :verify_none`, fallback for a provider certificate
      that does not chain to a public CA); `"verify"` — TLS with
      full verification against the system CA store (Postgrex sets
      SNI from the connection hostname). Anything else raises: a
      typo must never silently leave the connection unencrypted.
    * When `DATABASE_SSL` is unset, the mode implied by the URL is
      used: `sslmode=require`/`ssl=true` → encrypt without
      verification, `sslmode=verify-ca`/`verify-full` → verify,
      `sslmode=disable`/`ssl=false` → no SSL. No hint in the URL
      means no SSL (previous behaviour, e.g. a private network).

  Called from `config/runtime.exs` at boot, so the release
  `bin/migrate` and the app share the same settings.
  """

  @stripped_params ~w(sslmode channel_binding ssl)

  @doc """
  Strips provider query parameters Ecto/Postgrex do not understand
  (`sslmode`, `channel_binding`, `ssl`) from a database URL.

  Returns `{clean_url, implied_mode}` where `implied_mode` is
  `:off`, `:encrypt`, `:verify`, or `nil` when the URL carries no
  SSL hint. Other query parameters are kept untouched.
  """
  def normalize_url(url) when is_binary(url) do
    # Secret yang ditempel lewat dashboard kadang membawa spasi,
    # newline, atau tanda kutip pembungkus; ketiganya membuat
    # Ecto gagal membaca nama database dari URL.
    url = url |> String.trim() |> strip_wrapping_quotes()
    uri = URI.parse(url)

    if uri.path in [nil, "", "/"] do
      raise ArgumentError,
            "DATABASE_URL tidak membawa nama database " <>
              "(bentuk yang benar: postgresql://user:pass@host:5432/nama_database). " <>
              "Scheme terbaca: #{inspect(uri.scheme)}, host terbaca: " <>
              "#{if uri.host, do: "ada", else: "tidak ada"}."
    end

    case uri.query do
      nil ->
        {url, nil}

      query ->
        params = URI.decode_query(query)
        implied = implied_mode(params)

        kept =
          params
          |> Map.drop(@stripped_params)
          |> URI.encode_query()

        clean = URI.to_string(%{uri | query: if(kept == "", do: nil, else: kept)})
        {clean, implied}
    end
  end

  @doc """
  Returns Repo config options for the given `DATABASE_SSL` value and
  the mode implied by the database URL (see `normalize_url/1`):
  `[]` for no SSL, or `[ssl: [...]]` for Postgrex.
  """
  def options(env_value, implied_mode \\ nil)

  def options(nil, implied_mode), do: mode_options(implied_mode || :off)

  def options(env_value, _implied_mode) when is_binary(env_value) do
    case env_value |> String.trim() |> String.downcase() do
      mode when mode in ["", "false", "0"] -> mode_options(:off)
      mode when mode in ["true", "1"] -> mode_options(:encrypt)
      "verify" -> mode_options(:verify)
      other -> raise ArgumentError, unknown_message(other)
    end
  end

  defp strip_wrapping_quotes(<<quote, rest::binary>>)
       when quote in [?", ?'] and byte_size(rest) > 0 do
    if String.ends_with?(rest, <<quote>>) do
      rest |> binary_part(0, byte_size(rest) - 1) |> String.trim()
    else
      <<quote, rest::binary>>
    end
  end

  defp strip_wrapping_quotes(url), do: url

  defp implied_mode(%{"sslmode" => sslmode}) do
    case String.downcase(sslmode) do
      "disable" -> :off
      "require" -> :encrypt
      mode when mode in ["verify-ca", "verify-full"] -> :verify
      _ -> nil
    end
  end

  defp implied_mode(%{"ssl" => ssl}) do
    case String.downcase(ssl) do
      "true" -> :encrypt
      "false" -> :off
      _ -> nil
    end
  end

  defp implied_mode(_params), do: nil

  defp mode_options(:off), do: []
  defp mode_options(:encrypt), do: [ssl: [verify: :verify_none]]

  defp mode_options(:verify) do
    [ssl: [verify: :verify_peer, cacerts: :public_key.cacerts_get()]]
  end

  defp unknown_message(other) do
    "DATABASE_SSL tidak dikenal: #{inspect(other)}. " <>
      "Nilai yang valid: \"false\" (tanpa SSL), \"true\" " <>
      "(enkripsi tanpa verifikasi sertifikat), atau " <>
      "\"verify\" (verifikasi penuh, disarankan)."
  end
end
