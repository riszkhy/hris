defmodule Hris.Notifications.Workers.EmailDelivery do
  @moduledoc """
  Pengiriman email notifikasi (FR-10 Sprint 12, spesifikasi §6).

  - Antrean `notifications`, maks 5 percobaan, backoff bawaan Oban.
  - Job unik per delivery selama masih antre/berjalan, supaya
    enqueue ganda tidak mengirim dua email; sesudah job selesai,
    delivery `tertunda_prasyarat` boleh dijadwalkan ulang (§7.6).
  - Mailer belum terkonfigurasi (adapter Logger): deliver TIDAK
    dipanggil, delivery `tertunda_prasyarat`, job selesai tanpa
    retry — email tidak diklaim terkirim (UAT-22).
  - Penerima berubah nonaktif sebelum job jalan:
    `dilewati_tanpa_akun`, selesai tanpa retry.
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
  require Logger

  alias Hris.Accounts.User
  alias Hris.Notifications
  alias Hris.Notifications.{Delivery, Email}
  alias Hris.Repo

  def new_job(delivery_id) when is_integer(delivery_id) do
    new(%{"delivery_id" => delivery_id})
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"delivery_id" => delivery_id}, attempt: attempt}) do
    delivery =
      Repo.one(
        from d in Delivery,
          where: d.id == ^delivery_id,
          preload: [:notification, :recipient_user]
      )

    cond do
      is_nil(delivery) ->
        :ok

      delivery.status in ["terkirim", "dilewati_preferensi", "dilewati_tanpa_akun"] ->
        :ok

      not match?(%User{status: "aktif"}, delivery.recipient_user) ->
        update_delivery(delivery, %{status: "dilewati_tanpa_akun"})
        :ok

      is_nil(delivery.notification) ->
        update_delivery(delivery, %{
          status: "gagal",
          last_error: "Notifikasi sumber tidak ditemukan"
        })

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

  defp deliver(delivery, attempt) do
    email = Email.build(delivery.notification, delivery.recipient_user)
    attempts = delivery.attempts + 1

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

        if attempt >= 5 do
          update_delivery(delivery, %{status: "gagal", attempts: attempts, last_error: error})
        else
          update_delivery(delivery, %{status: "menunggu", attempts: attempts, last_error: error})
        end

        Logger.warning(
          "Email notifikasi delivery #{delivery.id} gagal (percobaan #{attempt}): #{error}"
        )

        {:error, error}
    end
  rescue
    error ->
      attempts = delivery.attempts + 1
      message = Exception.message(error)

      if attempt >= 5 do
        update_delivery(delivery, %{status: "gagal", attempts: attempts, last_error: message})
      else
        update_delivery(delivery, %{status: "menunggu", attempts: attempts, last_error: message})
      end

      {:error, message}
  end

  defp update_delivery(delivery, attrs) do
    {:ok, _updated} =
      delivery
      |> Delivery.changeset(attrs)
      |> Repo.update()

    :ok
  end

  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(%{message: message}) when is_binary(message), do: message
  defp format_error(reason), do: inspect(reason) |> String.slice(0, 500)
end
