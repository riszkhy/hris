defmodule Hris.Attendance.Storage do
  @moduledoc """
  Penyimpanan selfie check-in (FR-03).

  Produksi wajib object storage S3-compatible (SRS §9), bukan disk
  lokal. Provider masih TBD (OI-13: R2 vs IDCloudHost), jadi akses
  lewat behaviour ini dengan dua adapter:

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
