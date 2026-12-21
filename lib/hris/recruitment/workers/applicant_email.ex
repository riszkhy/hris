defmodule Hris.Recruitment.Workers.ApplicantEmail do
  @moduledoc """
  Email konfirmasi lamaran ke pelamar (FR-12 Sprint 14 §5.5).
  Mailer belum aktif -> `tertunda_prasyarat`, tidak diklaim
  terkirim; tertunda > 7 hari tidak dikirim susulan
  (`dilewati_basi`). Isi netral: tanpa tautan aksi/token, tanpa
  data pelamar lain.
  """
  use Oban.Worker,
    queue: :notifications,
    max_attempts: 5,
    unique: [
      fields: [:args],
      period: :infinity,
      states: [:scheduled, :available, :executing, :retryable]
    ]

  import Ecto.Query, warn: false
  import Swoosh.Email, except: [from: 2, new: 0, new: 1]
  require Logger

  alias Hris.Notifications
  alias Hris.Recruitment.{ApplicantEmailDelivery, Application}
  alias Hris.Repo

  @stale_seconds 7 * 86_400

  def new_job(delivery_id) when is_integer(delivery_id) do
    new(%{"applicant_delivery_id" => delivery_id})
  end

  @doc "Jadwalkan ulang email pelamar tertunda umur <= 7 hari (worker harian)."
  def reschedule_pending(now \\ DateTime.utc_now(:second)) do
    if Notifications.mailer_configured?() do
      cutoff = DateTime.add(now, -@stale_seconds, :second)

      deliveries =
        Repo.all(
          from d in ApplicantEmailDelivery,
            where: d.status == "tertunda_prasyarat" and d.inserted_at > ^cutoff,
            order_by: [asc: d.inserted_at]
        )

      # Yang sudah basi ditandai jujur, tidak dikirim susulan.
      Repo.update_all(
        from(d in ApplicantEmailDelivery,
          where: d.status == "tertunda_prasyarat" and d.inserted_at <= ^cutoff
        ),
        set: [status: "dilewati_basi", updated_at: now]
      )

      Enum.count(deliveries, fn delivery ->
        {:ok, _} =
          delivery
          |> ApplicantEmailDelivery.changeset(%{status: "menunggu", last_error: nil})
          |> Repo.update()

        {:ok, _job} = delivery.id |> new_job() |> Oban.insert()
        true
      end)
    else
      0
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"applicant_delivery_id" => delivery_id}, attempt: attempt}) do
    delivery =
      Repo.one(
        from d in ApplicantEmailDelivery,
          where: d.id == ^delivery_id,
          preload: [application: [:applicant, :job_opening]]
      )

    cond do
      is_nil(delivery) ->
        :ok

      delivery.status in ["terkirim", "dilewati_basi"] ->
        :ok

      stale?(delivery) ->
        update_delivery(delivery, %{status: "dilewati_basi"})
        :ok

      not Notifications.mailer_configured?() ->
        update_delivery(delivery, %{
          status: "tertunda_prasyarat",
          last_error:
            "Mailer belum terkonfigurasi (MAILGUN_API_KEY/MAILGUN_DOMAIN belum dipasang)"
        })

        :ok

      true ->
        deliver(delivery, attempt)
    end
  end

  defp stale?(%ApplicantEmailDelivery{inserted_at: inserted_at}) do
    DateTime.diff(DateTime.utc_now(:second), inserted_at, :second) > @stale_seconds and
      inserted_at != nil
  end

  defp deliver(delivery, attempt) do
    application = delivery.application
    attempts = delivery.attempts + 1

    email =
      Swoosh.Email.new()
      |> to(delivery.email)
      |> Swoosh.Email.from(Hris.Mailer.from_address())
      |> subject("[HRIS] Lamaran diterima — #{application.job_opening.title}")
      |> text_body(body(application))

    case Hris.Mailer.deliver(email) do
      {:ok, _metadata} ->
        update_delivery(delivery, %{
          status: "terkirim",
          attempts: attempts,
          sent_at: DateTime.utc_now(:second),
          last_error: nil
        })

        :ok

      {:error, reason} ->
        error = format_error(reason)
        status = if attempt >= 5, do: "gagal", else: "menunggu"

        update_delivery(delivery, %{status: status, attempts: attempts, last_error: error})
        Logger.warning("Email pelamar delivery #{delivery.id} gagal: #{error}")
        {:error, error}
    end
  rescue
    error ->
      attempts = delivery.attempts + 1
      message = Exception.message(error)
      status = if attempt >= 5, do: "gagal", else: "menunggu"
      update_delivery(delivery, %{status: status, attempts: attempts, last_error: message})
      {:error, message}
  end

  defp body(%Application{} = application) do
    """
    Halo #{application.applicant.name},

    Terima kasih, lamaran Anda untuk posisi #{application.job_opening.title} sudah kami terima.

    HR akan menghubungi Anda bila lamaran lanjut ke tahap berikutnya. Anda tidak perlu membalas email ini.

    Data dan CV Anda diproses untuk keperluan rekrutmen sesuai persetujuan yang Anda berikan saat melamar. Bila ingin data Anda dihapus, silakan hubungi HR.

    Email otomatis dari HRIS — jangan balas email ini.
    """
  end

  defp update_delivery(delivery, attrs) do
    {:ok, _updated} =
      delivery
      |> ApplicantEmailDelivery.changeset(attrs)
      |> Repo.update()

    :ok
  end

  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(%{message: message}) when is_binary(message), do: message
  defp format_error(reason), do: inspect(reason) |> String.slice(0, 500)
end
