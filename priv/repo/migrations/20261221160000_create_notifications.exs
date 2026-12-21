defmodule Hris.Repo.Migrations.CreateNotifications do
  @moduledoc """
  Sprint 12 (FR-10 notifikasi in-app + email, disetujui Riszkhy
  21 Des 2026):

  - `notifications`: kabar in-app per penerima, isi siap-tampil,
    `dedupe_key` unik per penerima (penegak idempoten di database).
  - `notification_deliveries`: catatan pengiriman email per
    notifikasi (status menunggu/terkirim/gagal/tertunda_prasyarat/
    dilewati_preferensi/dilewati_tanpa_akun). `notification_id`
    nullable disiapkan untuk email tanpa baris in-app.
  - `notification_preferences`: preferensi email per kategori;
    tidak ada baris = aktif (default semua menyala).

  Tanpa permission baru dan tanpa backfill: pengajuan yang sudah
  menunggu sebelum deploy tidak menghasilkan kabar surut; pengingat
  antrean harian akan mengabari yang umurnya > 2 hari pada jalan
  pertama sesudah deploy (disengaja, spesifikasi §9). Peristiwa
  registrasi TIDAK dinotifikasi (keputusan Riszkhy 21 Des 2026),
  jadi tidak ada tipe peristiwa registrasi; kategori `sistem` tetap
  ada di check constraint + preferensi sesuai spesifikasi.
  """
  use Ecto.Migration

  @event_types ~w(
    overtime_pending_supervisor overtime_pending_hr
    overtime_approved_supervisor overtime_rejected_supervisor
    overtime_approved_hr overtime_rejected_hr
    leave_pending_supervisor leave_pending_hr
    leave_approved_supervisor leave_rejected_supervisor
    leave_approved_hr leave_rejected_hr
    correction_submitted correction_approved correction_rejected
    payslip_published payroll_cutoff
    contract_expiring probation_expiring document_expiring
    carryover_expiring carryover_expiring_summary
    daily21_alert queue_reminder
  )

  def up do
    create table(:notifications) do
      add :recipient_user_id, references(:users, on_delete: :delete_all), null: false
      add :event_type, :string, null: false
      add :category, :string, null: false
      add :title, :string, null: false
      add :body, :text, null: false
      add :path, :string
      add :entity_type, :string
      add :entity_id, :bigint
      add :dedupe_key, :string, null: false
      add :read_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:notifications, [:recipient_user_id, :dedupe_key],
             name: :notifications_recipient_dedupe_unique
           )

    create index(:notifications, [:recipient_user_id, :read_at, :inserted_at],
             name: :notifications_recipient_read_inserted_index
           )

    event_types_sql = Enum.map_join(@event_types, ", ", &"'#{&1}'")

    create constraint(:notifications, :notifications_event_type_must_be_valid,
             check: "event_type IN (#{event_types_sql})"
           )

    create constraint(:notifications, :notifications_category_must_be_valid,
             check: "category IN ('approval', 'keputusan', 'pengingat', 'sistem')"
           )

    create table(:notification_deliveries) do
      add :notification_id, references(:notifications, on_delete: :delete_all)
      add :recipient_user_id, references(:users, on_delete: :delete_all), null: false
      add :channel, :string, null: false, default: "email"
      add :status, :string, null: false, default: "menunggu"
      add :attempts, :integer, null: false, default: 0
      add :last_error, :text
      add :sent_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:notification_deliveries, [:status, :inserted_at],
             name: :notification_deliveries_status_inserted_index
           )

    create unique_index(:notification_deliveries, [:notification_id, :channel],
             name: :notification_deliveries_notification_channel_unique,
             where: "notification_id IS NOT NULL"
           )

    create constraint(:notification_deliveries, :notification_deliveries_channel_must_be_valid,
             check: "channel IN ('email')"
           )

    create constraint(:notification_deliveries, :notification_deliveries_status_must_be_valid,
             check:
               "status IN ('menunggu', 'terkirim', 'gagal', 'tertunda_prasyarat', " <>
                 "'dilewati_preferensi', 'dilewati_tanpa_akun')"
           )

    create table(:notification_preferences) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :category, :string, null: false
      add :channel, :string, null: false, default: "email"
      add :enabled, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    create unique_index(:notification_preferences, [:user_id, :category, :channel],
             name: :notification_preferences_user_category_channel_unique
           )

    create constraint(:notification_preferences, :notification_preferences_category_must_be_valid,
             check: "category IN ('approval', 'keputusan', 'pengingat', 'sistem')"
           )

    create constraint(:notification_preferences, :notification_preferences_channel_must_be_valid,
             check: "channel IN ('email')"
           )
  end

  def down do
    drop table(:notification_preferences)
    drop table(:notification_deliveries)
    drop table(:notifications)
  end
end
