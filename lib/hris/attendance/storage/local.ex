defmodule Hris.Attendance.Storage.Local do
  @moduledoc """
  Adapter selfie filesystem lokal — **hanya dev/test**.

  Produksi memakai `Hris.Attendance.Storage.S3` (object storage
  S3-compatible, SRS §9). Direktori dari config
  `:hris, :selfie_storage, :local_dir` (default `priv/uploads/selfies`,
  gitignored) dan file hanya disajikan lewat controller
  terautentikasi, tidak pernah sebagai static publik.
  """
  @behaviour Hris.Attendance.Storage

  defp base_dir do
    :hris
    |> Application.get_env(:selfie_storage, [])
    |> Keyword.get(:local_dir, "priv/uploads/selfies")
  end

  defp path_for(key) do
    # Kunci dibuat server; tetap cegah path traversal.
    if String.contains?(key, "..") do
      nil
    else
      Path.join(base_dir(), key)
    end
  end

  @impl true
  def put(key, binary, _content_type) do
    case path_for(key) do
      nil ->
        {:error, :invalid_key}

      path ->
        with :ok <- File.mkdir_p(Path.dirname(path)),
             :ok <- File.write(path, binary) do
          :ok
        end
    end
  end

  @impl true
  def fetch(key) do
    case path_for(key) do
      nil ->
        {:error, :invalid_key}

      path ->
        case File.read(path) do
          {:ok, binary} -> {:ok, binary, content_type_for(key)}
          {:error, :enoent} -> {:error, :not_found}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  @impl true
  def delete(key) do
    case path_for(key) do
      nil -> {:error, :invalid_key}
      path -> File.rm(path) |> normalize_delete()
    end
  end

  defp normalize_delete(:ok), do: :ok
  defp normalize_delete({:error, :enoent}), do: :ok
  defp normalize_delete(other), do: other

  defp content_type_for(key) do
    case Path.extname(key) do
      ".jpg" -> "image/jpeg"
      ".jpeg" -> "image/jpeg"
      ".png" -> "image/png"
      ".webp" -> "image/webp"
      ".pdf" -> "application/pdf"
      _ -> "application/octet-stream"
    end
  end
end
