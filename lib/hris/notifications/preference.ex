defmodule Hris.Notifications.Preference do
  @moduledoc """
  Preferensi email per kategori (FR-10, Sprint 12). Tidak ada baris =
  aktif (default semua kategori menyala); baris hanya dibuat saat
  pengguna mengubah preferensi. In-app tidak bisa dimatikan.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Hris.Notifications.Notification

  schema "notification_preferences" do
    field :category, :string
    field :channel, :string, default: "email"
    field :enabled, :boolean, default: true

    belongs_to :user, Hris.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(preference, attrs) do
    preference
    |> cast(attrs, [:user_id, :category, :channel, :enabled])
    |> validate_required([:user_id, :category, :channel])
    |> validate_inclusion(:category, Notification.categories())
    |> validate_inclusion(:channel, ~w(email))
    |> unique_constraint([:user_id, :category, :channel],
      name: :notification_preferences_user_category_channel_unique
    )
    |> assoc_constraint(:user)
    |> check_constraint(:category, name: :notification_preferences_category_must_be_valid)
    |> check_constraint(:channel, name: :notification_preferences_channel_must_be_valid)
  end
end
