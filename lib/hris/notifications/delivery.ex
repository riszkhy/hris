defmodule Hris.Notifications.Delivery do
  @moduledoc """
  Catatan pengiriman channel luar (sprint ini: email) per notifikasi
  (FR-10, Sprint 12). In-app tidak punya baris delivery — baris
  `notifications` itu sendiri adalah pengiriman in-app.

  Status: `menunggu` (job antre), `terkirim`, `gagal` (percobaan
  habis), `tertunda_prasyarat` (mailer belum terkonfigurasi — email
  TIDAK diklaim terkirim), `dilewati_preferensi` (kategori email
  dimatikan penerima), `dilewati_tanpa_akun` (akun penerima tidak
  lagi aktif saat job jalan).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @channels ~w(email)
  @statuses ~w(menunggu terkirim gagal tertunda_prasyarat dilewati_preferensi dilewati_tanpa_akun)

  schema "notification_deliveries" do
    field :channel, :string, default: "email"
    field :status, :string, default: "menunggu"
    field :attempts, :integer, default: 0
    field :last_error, :string
    field :sent_at, :utc_datetime

    belongs_to :notification, Hris.Notifications.Notification
    belongs_to :recipient_user, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def channels, do: @channels
  def statuses, do: @statuses

  def status_label("menunggu"), do: "Menunggu"
  def status_label("terkirim"), do: "Terkirim"
  def status_label("gagal"), do: "Gagal"
  def status_label("tertunda_prasyarat"), do: "Tertunda (mailer belum aktif)"
  def status_label("dilewati_preferensi"), do: "Dilewati (preferensi)"
  def status_label("dilewati_tanpa_akun"), do: "Dilewati (akun tidak aktif)"
  def status_label(other), do: other

  def changeset(delivery, attrs) do
    delivery
    |> cast(attrs, [
      :notification_id,
      :recipient_user_id,
      :channel,
      :status,
      :attempts,
      :last_error,
      :sent_at
    ])
    |> validate_required([:recipient_user_id, :channel, :status])
    |> validate_inclusion(:channel, @channels)
    |> validate_inclusion(:status, @statuses)
    |> validate_number(:attempts, greater_than_or_equal_to: 0)
    |> unique_constraint([:notification_id, :channel],
      name: :notification_deliveries_notification_channel_unique
    )
    |> assoc_constraint(:notification)
    |> assoc_constraint(:recipient_user)
    |> check_constraint(:channel, name: :notification_deliveries_channel_must_be_valid)
    |> check_constraint(:status, name: :notification_deliveries_status_must_be_valid)
  end
end
