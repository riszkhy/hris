defmodule Hris.Attendance.Storage do
  @moduledoc """
  Penyimpanan selfie check-in (FR-03).

  Produksi wajib object storage S3-compatible (SRS §9), bukan disk
  lokal. Provider diputuskan IDCloudHost IS3 (19 Des 2026, bucket
  privat terpisah tanpa public-read), tapi secret + uji nyata ke IS3
  masih menunggu — sampai saat itu produksi menampilkan banner
  peringatan + log boot (lihat `production_warning?/0`), check-in
  tidak diblokir. Akses lewat behaviour ini dengan dua adapter:

  - `Hris.Attendance.Storage.Local` — filesystem lokal, **hanya
    dev/test**. File di direktori gitignored dan hanya disajikan
    lewat controller terautentikasi (HR / karyawan pemilik), tidak
    pernah static publik.
  - `Hris.Attendance.Storage.S3` — S3-compatible via HTTP SigV4
    (Req, tanpa dependensi AWS berat). Dipilih lewat env
    `SELFIE_STORAGE_ADAPTER=s3` + `S3_ENDPOINT`, `S3_BUCKET`,
    `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY`, `S3_REGION`.
    Bila dipilih tapi belum dikonfigurasi, operasi gagal dengan
    error jelas — tidak diam-diam jatuh ke disk lokal.
  """

  @callback put(key :: String.t(), binary :: binary(), content_type :: String.t()) ::
              :ok | {:error, term()}
  @callback fetch(key :: String.t()) ::
              {:ok, binary(), String.t()} | {:error, term()}
  @callback delete(key :: String.t()) :: :ok | {:error, term()}

  @max_bytes 5 * 1024 * 1024
  @content_types %{
    "image/jpeg" => "jpg",
    "image/png" => "png",
    "image/webp" => "webp"
  }

  def max_bytes, do: @max_bytes
  def allowed_content_types, do: Map.keys(@content_types)
  def extension_for(content_type), do: Map.get(@content_types, content_type)

  @doc "Adapter aktif dari config `:hris, :selfie_storage`."
  def adapter do
    :hris
    |> Application.get_env(:selfie_storage, [])
    |> Keyword.get(:adapter, Hris.Attendance.Storage.Local)
  end

  @doc """
  Status konfigurasi penyimpanan dari adapter aktif yang sebenarnya:

  - `:s3` — adapter S3 terpilih dan konfigurasi lengkap.
  - `:s3_not_configured` — adapter S3 terpilih tapi env belum lengkap
    (upload akan gagal jelas, tidak fallback ke disk lokal).
  - `:local` — adapter disk lokal dev/test (termasuk keadaan produksi
    bila `SELFIE_STORAGE_ADAPTER` belum diisi: file bisa hilang saat
    deploy/restart).
  """
  def status do
    case adapter() do
      Hris.Attendance.Storage.S3 ->
        if Hris.Attendance.Storage.S3.configured?(), do: :s3, else: :s3_not_configured

      _local ->
        :local
    end
  end

  @doc """
  Pagar pengaman produksi: true bila lingkungan produksi tapi
  penyimpanan belum S3 terkonfigurasi. Banner Absensi HR/Absensi Saya
  dan log boot memakai ini; dev/test tidak diperingatkan.
  """
  def production_warning? do
    Application.get_env(:hris, :env) == :prod and status() != :s3
  end

  @doc "Log peringatan boot produksi bila penyimpanan belum aman. Mengembalikan status."
  def warn_if_production_unsafe do
    require Logger

    if production_warning?() do
      Logger.warning(
        "PENYIMPANAN SELFIE/SURAT DOKTER BELUM DIKONFIGURASI (status: #{status()}): " <>
          "produksi belum memakai object storage S3 (IDCloudHost IS3). " <>
          "File selfie check-in dan surat dokter bisa hilang saat deploy/restart. " <>
          "Pasang Fly secrets SELFIE_STORAGE_ADAPTER=s3, S3_ENDPOINT, S3_BUCKET, " <>
          "S3_ACCESS_KEY_ID, S3_SECRET_ACCESS_KEY, S3_REGION. Check-in tidak diblokir."
      )
    end

    status()
  end

  def put(key, binary, content_type), do: adapter().put(key, binary, content_type)
  def fetch(key), do: adapter().fetch(key)
  def delete(key), do: adapter().delete(key)

  @doc """
  Validasi selfie sebelum disimpan: wajib ada, tipe gambar yang
  diizinkan (jpg/png/webp), maks 5 MB.
  """
  def validate_selfie(nil), do: {:error, :selfie_required}

  def validate_selfie(%{binary: binary, content_type: content_type}) do
    cond do
      not is_binary(binary) or byte_size(binary) == 0 ->
        {:error, :selfie_required}

      content_type not in allowed_content_types() ->
        {:error, :selfie_invalid_type}

      byte_size(binary) > @max_bytes ->
        {:error, :selfie_too_large}

      true ->
        :ok
    end
  end

  def validate_selfie(_other), do: {:error, :selfie_required}

  @doc "Kunci objek selfie yang tidak bisa ditebak."
  def selfie_key(employee_id, %Date{} = date, content_type) do
    ext = extension_for(content_type) || "bin"
    unique = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
    "selfies/#{employee_id}/#{Date.to_iso8601(date)}/#{unique}.#{ext}"
  end
end
