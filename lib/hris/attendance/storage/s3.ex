defmodule Hris.Attendance.Storage.S3 do
  @moduledoc """
  Adapter selfie object storage S3-compatible (produksi, SRS §9).

  Provider diputuskan IDCloudHost IS3 (19 Des 2026, bucket privat
  tanpa public-read), tapi adapter ini BELUM pernah diuji ke IS3
  nyata — uji upload/baca/hapus + URL langsung 403 dilakukan setelah
  Riszkhy memasang secret, sebelum diklaim jalan. Adapter memakai
  HTTP SigV4 lewat Req tanpa dependensi AWS. Konfigurasi env
  disamakan dengan Singharsa (19 Des 2026; dibaca `config/runtime.exs`
  ke config `:hris, :selfie_storage`):

  - `R2_ENDPOINT` (endpoint IS3, bare-host dinormalisasi `https://`),
    `R2_BUCKET` (mis. `hris-selfie`, privat terpisah — bukan bucket
    Singharsa), `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`; lengkap =
    adapter ini otomatis, region default `"auto"` seperti Singharsa
  - Nama lama `S3_ENDPOINT`/`S3_BUCKET`/`S3_ACCESS_KEY_ID`/
    `S3_SECRET_ACCESS_KEY`/`S3_REGION` dan `SELFIE_STORAGE_ADAPTER=s3`
    tetap didukung sebagai fallback/override
  - `S3_ADDRESSING_STYLE` — `path` (default, `{endpoint}/{bucket}/{key}`)
    atau `virtual` (`{bucket}.{endpoint-host}/{key}`) bila IS3
    menolak path-style saat uji nyata

  Bila adapter dipilih tapi konfigurasi belum lengkap, semua operasi
  mengembalikan `{:error, :s3_not_configured}` dengan jelas — tidak
  ada fallback diam-diam ke disk lokal di produksi.
  """
  @behaviour Hris.Attendance.Storage

  defp config do
    cfg = Application.get_env(:hris, :selfie_storage, [])

    %{
      endpoint: Keyword.get(cfg, :s3_endpoint),
      bucket: Keyword.get(cfg, :s3_bucket),
      access_key_id: Keyword.get(cfg, :s3_access_key_id),
      secret_access_key: Keyword.get(cfg, :s3_secret_access_key),
      region: Keyword.get(cfg, :s3_region) || "auto",
      addressing_style: Keyword.get(cfg, :s3_addressing_style) || "path"
    }
  end

  @doc "True bila adapter S3 terpilih dengan konfigurasi lengkap dan style valid."
  def configured?, do: configured?(config())

  defp configured?(%{
         endpoint: e,
         bucket: b,
         access_key_id: a,
         secret_access_key: s,
         addressing_style: style
       }) do
    Enum.all?([e, b, a, s], &(is_binary(&1) and &1 != "")) and style in ["path", "virtual"]
  end

  @impl true
  def put(key, binary, content_type) do
    cfg = config()

    if configured?(cfg) do
      case request(cfg, :put, key, binary, content_type) do
        {:ok, %{status: status}} when status in 200..299 -> :ok
        {:ok, %{status: status}} -> {:error, {:s3_status, status}}
        {:error, reason} -> {:error, reason}
      end
    else
      {:error, :s3_not_configured}
    end
  end

  @impl true
  def fetch(key) do
    cfg = config()

    if configured?(cfg) do
      case request(cfg, :get, key, "", nil) do
        {:ok, %{status: 200, body: body, headers: headers}} ->
          {:ok, body, header(headers, "content-type") || "application/octet-stream"}

        {:ok, %{status: 404}} ->
          {:error, :not_found}

        {:ok, %{status: status}} ->
          {:error, {:s3_status, status}}

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:error, :s3_not_configured}
    end
  end

  @impl true
  def delete(key) do
    cfg = config()

    if configured?(cfg) do
      case request(cfg, :delete, key, "", nil) do
        {:ok, %{status: status}} when status in 200..299 or status == 404 -> :ok
        {:ok, %{status: status}} -> {:error, {:s3_status, status}}
        {:error, reason} -> {:error, reason}
      end
    else
      {:error, :s3_not_configured}
    end
  end

  defp header(headers, name) do
    case Map.get(headers, name) do
      [value | _] -> value
      value when is_binary(value) -> value
      _ -> nil
    end
  end

  defp request(cfg, method, key, body, content_type) do
    %{url: url, headers: headers} =
      build_signed_request(cfg, method, key, body, content_type, DateTime.utc_now())

    Req.request(method: method, url: url, headers: headers, body: body, retry: false)
  end

  @doc false
  # Target URL/host/path untuk satu objek menurut addressing style.
  # Path-style: {endpoint}/{bucket}/{key}; virtual-host:
  # {scheme}://{bucket}.{endpoint-host}[:port]/{key}.
  def request_target(cfg, key) do
    uri = cfg.endpoint |> Hris.Attendance.Storage.normalize_endpoint() |> URI.parse()

    {host, path} =
      case cfg.addressing_style do
        "virtual" -> {"#{cfg.bucket}.#{uri.host}", "/" <> key}
        _path -> {uri.host, "/" <> cfg.bucket <> "/" <> key}
      end

    host_header =
      if uri.port && uri.port != URI.default_port(uri.scheme || "https") do
        "#{host}:#{uri.port}"
      else
        host
      end

    url = URI.to_string(%{uri | host: host, path: path})
    %{url: url, host: host_header, path: path}
  end

  @doc false
  # Bangun URL + header bertanda tangan SigV4 (deterministik untuk
  # `now` yang diberikan, supaya bisa diuji unit tanpa jaringan).
  def build_signed_request(cfg, method, key, body, content_type, now) do
    %{url: url, host: host, path: path} = request_target(cfg, key)

    amz_date = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    date_stamp = Calendar.strftime(now, "%Y%m%d")
    payload_hash = sha256_hex(body)

    headers = %{
      "host" => host,
      "x-amz-content-sha256" => payload_hash,
      "x-amz-date" => amz_date
    }

    headers =
      if content_type, do: Map.put(headers, "content-type", content_type), else: headers

    signed_headers = headers |> Map.keys() |> Enum.sort() |> Enum.join(";")

    canonical_headers =
      headers
      |> Enum.sort()
      |> Enum.map_join("", fn {k, v} -> "#{k}:#{String.trim(v)}\n" end)

    canonical_request =
      Enum.join(
        [
          method |> Atom.to_string() |> String.upcase(),
          path,
          "",
          canonical_headers,
          signed_headers,
          payload_hash
        ],
        "\n"
      )

    scope = "#{date_stamp}/#{cfg.region}/s3/aws4_request"

    string_to_sign =
      Enum.join(["AWS4-HMAC-SHA256", amz_date, scope, sha256_hex(canonical_request)], "\n")

    signing_key =
      ("AWS4" <> cfg.secret_access_key)
      |> hmac(date_stamp)
      |> hmac(cfg.region)
      |> hmac("s3")
      |> hmac("aws4_request")

    signature = signing_key |> hmac(string_to_sign) |> Base.encode16(case: :lower)

    authorization =
      "AWS4-HMAC-SHA256 Credential=#{cfg.access_key_id}/#{scope}, " <>
        "SignedHeaders=#{signed_headers}, Signature=#{signature}"

    req_headers =
      headers
      |> Map.delete("host")
      |> Map.put("authorization", authorization)
      |> Enum.to_list()

    %{url: url, headers: req_headers, signed_headers: signed_headers, signature: signature}
  end

  defp sha256_hex(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
  defp hmac(key, data), do: :crypto.mac(:hmac, :sha256, key, data)
end
