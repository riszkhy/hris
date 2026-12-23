defmodule Hris.Notifications.Email do
  @moduledoc """
  Email notifikasi teks polos Bahasa Indonesia (FR-10 Sprint 12,
  spesifikasi §6.2): subjek `[HRIS] <judul>`, badan dari isi
  notifikasi yang sama dengan in-app, tautan absolut dari
  `Endpoint.url()` (host `PHX_HOST`). Tanpa nominal gaji, tanpa
  alasan pengajuan, tanpa lampiran.
  """

  import Ecto.Query, warn: false
  import Swoosh.Email, except: [from: 2]

  alias Hris.Employees.Employee
  alias Hris.Notifications.Notification
  alias Hris.Repo

  @doc "Bangun email untuk `notification` ke `recipient` (user)."
  def build(%Notification{} = notification, recipient) do
    new()
    |> to(recipient.email)
    |> Swoosh.Email.from(Hris.Mailer.from_address())
    |> subject("[HRIS] " <> notification.title)
    |> text_body(body(notification, recipient))
  end

  defp body(notification, recipient) do
    greeting =
      case employee_name(recipient.id) do
        nil -> "Halo,"
        name -> "Halo #{name},"
      end

    link =
      if notification.path do
        "\n\nBuka di HRIS: #{HrisWeb.Endpoint.url()}#{notification.path}"
      else
        ""
      end

    """
    #{greeting}

    #{notification.email_body || notification.body}#{link}

    Email otomatis dari HRIS — jangan balas email ini. Atur preferensi email di menu Notifikasi.
    """
  end

  defp employee_name(user_id) do
    Repo.one(
      from e in Employee,
        where: e.user_id == ^user_id,
        select: e.name
    )
  end
end
