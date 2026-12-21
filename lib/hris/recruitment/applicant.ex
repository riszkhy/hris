defmodule Hris.Recruitment.Applicant do
  @moduledoc """
  Pelamar (FR-12 Sprint 14): identitas dikenali dari email
  ternormalisasi. Hapus retensi = tombstone + identitas dikosongkan
  konteks; baris lamaran dipertahankan anonim untuk statistik.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "applicants" do
    field :name, :string
    field :email, :string
    field :phone, :string
    field :note, :string
    field :deleted_at, :utc_datetime
    field :delete_reason, :string

    belongs_to :deleted_by, Hris.Accounts.User
    has_many :applications, Hris.Recruitment.Application

    timestamps(type: :utc_datetime)
  end

  def changeset(applicant, attrs) do
    applicant
    |> cast(attrs, [:name, :email, :phone, :note])
    |> update_change(:name, &trim/1)
    |> update_change(:email, &normalize_email/1)
    |> update_change(:phone, &trim_or_nil/1)
    |> update_change(:note, &trim_or_nil/1)
    |> validate_required([:name, :email, :phone])
    |> validate_length(:name, min: 3, max: 100)
    |> validate_length(:email, max: 160)
    |> validate_format(:email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/,
      message: "format email tidak valid"
    )
    |> validate_length(:phone, max: 20)
    |> validate_phone()
    |> validate_length(:note, max: 1_000)
    |> unique_constraint(:email, name: :applicants_email_unique_active)
    |> check_constraint(:delete_reason, name: :applicants_delete_needs_reason)
  end

  @doc "Email ternormalisasi: trim + huruf kecil (identitas pelamar)."
  def normalize_email(email) when is_binary(email),
    do: email |> String.trim() |> String.downcase()

  def normalize_email(other), do: other

  defp validate_phone(changeset) do
    phone = get_field(changeset, :phone)

    cond do
      phone in [nil, ""] ->
        changeset

      not Regex.match?(~r/^[+0-9][0-9\s\-]*$/, phone) ->
        add_error(changeset, :phone, "nomor telepon hanya boleh digit, +, spasi, dan -")

      true ->
        digits = phone |> String.replace(~r/\D/, "") |> String.length()

        if digits < 9 or digits > 15 do
          add_error(changeset, :phone, "nomor telepon harus 9-15 digit")
        else
          changeset
        end
    end
  end

  defp trim(value) when is_binary(value), do: String.trim(value)
  defp trim(value), do: value

  defp trim_or_nil(nil), do: nil

  defp trim_or_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_or_nil(value), do: value
end
