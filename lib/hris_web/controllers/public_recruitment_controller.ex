defmodule HrisWeb.PublicRecruitmentController do
  @moduledoc """
  Halaman publik lowongan (FR-12 Sprint 14, OI-24): tanpa login,
  tanpa akun, layout ramping tanpa menu internal. Submit lamaran
  controller POST multipart (tanpa websocket publik), CSRF pipeline
  browser tetap berlaku.

  Anti-spam berlapis tanpa vendor (§5.3 spesifikasi): rate limiter
  IP/email/IP+lowongan atomik (submit gagal validasi + honeypot
  tetap terhitung), honeypot senyap seolah sukses, waktu isi
  minimum 3 detik dari token bertanda tangan, token > 2 jam form
  dimuat ulang. Lowongan draf/ditutup/lewat tanggal = 404 konsisten.
  """
  use HrisWeb, :controller

  require Logger

  alias Hris.Employees.Employee
  alias Hris.RateLimiter
  alias Hris.Recruitment

  @form_token_salt "recruitment application form"
  @min_fill_seconds 3
  @max_form_age_seconds 7_200

  def index(conn, _params) do
    render(conn, :index,
      openings: Recruitment.list_public_openings(),
      page_title: "Lowongan Kerja"
    )
  end

  def show(conn, %{"id" => id}) do
    case Recruitment.get_public_opening(id) do
      nil -> not_found(conn)
      opening -> render(conn, :show, opening: opening, page_title: opening.title)
    end
  end

  def new(conn, %{"id" => id}) do
    case Recruitment.get_public_opening(id) do
      nil ->
        not_found(conn)

      opening ->
        render_form(conn, opening, %{}, [])
    end
  end

  def create(conn, %{"id" => id} = params) do
    opening = Recruitment.get_public_opening(id)
    application_params = params["application"] || %{}

    cond do
      is_nil(opening) ->
        not_found(conn)

      true ->
        ip = RateLimiter.client_ip(conn.req_headers, conn.remote_ip)
        email = application_params["email"] || ""

        case RateLimiter.check_and_record_application(ip, email, opening.id) do
          {:error, _retry_after} ->
            conn
            |> put_flash(
              :error,
              "Terlalu banyak lamaran dari jaringan ini. Coba lagi nanti."
            )
            |> redirect(to: ~p"/lowongan/#{opening.id}/lamar")

          :ok ->
            handle_create(conn, opening, application_params)
        end
    end
  end

  defp handle_create(conn, opening, params) do
    cond do
      honeypot_filled?(params) ->
        # Senyap seolah sukses: bot tidak belajar apa pun, tidak ada
        # data disimpan, tidak ada notifikasi.
        Logger.info("Lamaran publik honeypot terisi (lowongan #{opening.id}), dibuang senyap.")
        render(conn, :thanks, opening: opening, page_title: "Lamaran Terkirim")

      true ->
        case check_form_age(params["form_token"]) do
          :too_fast ->
            render_form(conn, opening, params, [
              "Form terkirim terlalu cepat. Periksa isian Anda lalu kirim lagi."
            ])

          :expired ->
            render_form(conn, opening, params, [
              "Form sudah kedaluwarsa. Isian teks dipertahankan, silakan pilih ulang berkas CV lalu kirim lagi."
            ])

          :invalid ->
            render_form(conn, opening, params, [
              "Form tidak valid. Muat ulang halaman lalu coba lagi."
            ])

          :ok ->
            submit_application(conn, opening, params)
        end
    end
  end

  defp submit_application(conn, opening, params) do
    file = upload_file(params["cv"])

    case Recruitment.apply_public(opening.id, params, file) do
      {:ok, _application} ->
        render(conn, :thanks, opening: opening, page_title: "Lamaran Terkirim")

      {:error, :duplicate_application} ->
        render_form(conn, opening, params, ["Anda sudah melamar posisi ini."])

      {:error, :consent_required} ->
        render_form(conn, opening, params, [
          "Persetujuan pemrosesan data wajib dicentang."
        ])

      {:error, :storage_not_configured} ->
        render_form(conn, opening, params, [
          "Lamaran online sedang tidak tersedia, silakan hubungi HR."
        ])

      {:error, :opening_closed} ->
        not_found(conn)

      {:error, :document_file_required} ->
        render_form(conn, opening, params, ["CV wajib diunggah."])

      {:error, :document_too_large} ->
        render_form(conn, opening, params, ["CV melebihi batas 10 MB."])

      {:error, reason} when reason in [:document_invalid_type, :document_content_mismatch] ->
        render_form(conn, opening, params, [
          "CV harus berformat PDF, JPG, PNG, atau WebP yang valid."
        ])

      {:error, %Ecto.Changeset{} = changeset} ->
        render_form(conn, opening, params, changeset_messages(changeset))

      {:error, _other} ->
        render_form(conn, opening, params, [
          "Lamaran gagal terkirim. Coba lagi, atau hubungi HR bila terus gagal."
        ])
    end
  end

  defp render_form(conn, opening, params, errors) do
    render(conn, :new,
      opening: opening,
      params: params,
      errors: errors,
      form_token: sign_form_token(),
      consent_text: Recruitment.consent_text(),
      storage_blocked: Recruitment.storage_blocked?(),
      page_title: "Lamar — #{opening.title}"
    )
  end

  defp not_found(conn) do
    conn
    |> put_status(:not_found)
    |> put_view(HrisWeb.ErrorHTML)
    |> render(:"404")
  end

  defp honeypot_filled?(params) do
    case params["website"] do
      value when is_binary(value) -> String.trim(value) != ""
      _ -> false
    end
  end

  @doc "Token waktu render form bertanda tangan (anti submit instan)."
  def sign_form_token(now \\ System.system_time(:second)) do
    Phoenix.Token.sign(HrisWeb.Endpoint, @form_token_salt, now)
  end

  defp check_form_age(token) when is_binary(token) do
    case Phoenix.Token.verify(HrisWeb.Endpoint, @form_token_salt, token,
           max_age: @max_form_age_seconds
         ) do
      {:ok, rendered_at} ->
        age = System.system_time(:second) - rendered_at

        cond do
          age < @min_fill_seconds -> :too_fast
          age > @max_form_age_seconds -> :expired
          true -> :ok
        end

      {:error, :expired} ->
        :expired

      {:error, _reason} ->
        :invalid
    end
  end

  defp check_form_age(_token), do: :invalid

  defp upload_file(%Plug.Upload{} = upload) do
    case File.read(upload.path) do
      {:ok, binary} ->
        %{binary: binary, content_type: upload.content_type, filename: upload.filename}

      {:error, _reason} ->
        nil
    end
  end

  defp upload_file(_other), do: nil

  defp changeset_messages(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.flat_map(fn {field, messages} ->
      Enum.map(messages, fn message -> "#{field_label(field)} #{message}" end)
    end)
  end

  defp field_label(:name), do: "Nama lengkap"
  defp field_label(:email), do: "Email"
  defp field_label(:phone), do: "Telepon/WhatsApp"
  defp field_label(:cover_note), do: "Surat lamaran"
  defp field_label(field), do: to_string(field)

  @doc "Label status dicari untuk template publik."
  def employment_status_label(status), do: Employee.status_label(status)
end
