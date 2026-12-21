defmodule Hris.Recruitment.ApplicantEmailDelivery do
  @moduledoc """
  Email konfirmasi lamaran ke pelamar: tercatat jujur
  `tertunda_prasyarat` selama mailer belum aktif, dan yang tertunda
  > 7 hari tidak dikirim susulan (`dilewati_basi`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(menunggu terkirim gagal tertunda_prasyarat dilewati_basi)

  schema "applicant_email_deliveries" do
    field :email, :string
    field :status, :string, default: "menunggu"
    field :attempts, :integer, default: 0
    field :last_error, :string
    field :sent_at, :utc_datetime

    belongs_to :application, Hris.Recruitment.Application

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def changeset(delivery, attrs) do
    delivery
    |> cast(attrs, [:application_id, :email, :status, :attempts, :last_error, :sent_at])
    |> validate_required([:application_id, :email, :status])
    |> validate_inclusion(:status, @statuses)
    |> validate_number(:attempts, greater_than_or_equal_to: 0)
    |> assoc_constraint(:application)
    |> check_constraint(:status, name: :applicant_email_deliveries_status_must_be_valid)
  end
end
