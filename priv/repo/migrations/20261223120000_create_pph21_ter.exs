defmodule Hris.Repo.Migrations.CreatePph21Ter do
  @moduledoc """
  Sprint 19 (FR-17 PPh 21 TER otomatis, disetujui Riszkhy
  23 Des 2026 termasuk semua default usulan spesifikasi
  Sprint 19 OI-47..OI-51):

  - `employee_tax_profiles` (satu baris per karyawan per tahun
    pajak: status PTKP, klasifikasi pajak, status NPWP/NIK tanpa
    nomor penuh, saldo awal, zakat tahunan) +
    `employee_tax_profile_history`.
  - Kolom snapshot pajak di `payslips` (bruto pajak, hasil mesin,
    metode, kategori/tarif TER, override, penanda masa terakhir,
    rincian rekonsiliasi Desember) — semua nullable/default aman.
    Slip lama ditandai `manual_lama`, nominalnya tidak diubah dan
    tidak dihitung ulang.
  - Sisipkan permission `payroll.tax` ke role `hr`/`system_admin`
    live (pola Sprint 11-18). Permission 35 -> 36.

  Rollback hanya melepas tabel/kolom/permission baru; data payroll
  lama utuh.
  """
  use Ecto.Migration

  @ptkp_statuses "'tk0', 'tk1', 'tk2', 'tk3', 'k0', 'k1', 'k2', 'k3'"
  @tax_classes "'pegawai_tetap', 'tidak_tetap_bulanan', 'tidak_tetap_harian'"
  @npwp_statuses "'valid', 'tidak_ada', 'belum_dicek'"
  @methods "'ter_bulanan', 'rekonsiliasi', 'ter_harian', 'manual_lama'"

  def up do
    create table(:employee_tax_profiles) do
      add :employee_id, references(:employees, on_delete: :delete_all), null: false
      add :tax_year, :integer, null: false
      add :ptkp_status, :string, null: false
      add :tax_class, :string, null: false
      add :npwp_status, :string, null: false, default: "belum_dicek"
      add :npwp_checked_on, :date
      add :npwp_checked_by_id, references(:users, on_delete: :nilify_all)
      # Saldo awal tahun berjalan (§4.4): kosong = mulai dari nol,
      # dinyatakan begitu di rincian Desember.
      add :opening_gross, :bigint, null: false, default: 0
      add :opening_pph21, :bigint, null: false, default: 0
      add :opening_employee_contributions, :bigint, null: false, default: 0
      add :opening_months, :integer, null: false, default: 0
      add :opening_zakat, :bigint, null: false, default: 0
      add :annual_zakat, :bigint, null: false, default: 0
      add :opening_source, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:employee_tax_profiles, [:employee_id, :tax_year],
             name: :employee_tax_profiles_employee_year_unique
           )

    create constraint(:employee_tax_profiles, :employee_tax_profiles_ptkp_valid,
             check: "ptkp_status IN (#{@ptkp_statuses})"
           )

    create constraint(:employee_tax_profiles, :employee_tax_profiles_class_valid,
             check: "tax_class IN (#{@tax_classes})"
           )

    create constraint(:employee_tax_profiles, :employee_tax_profiles_npwp_valid,
             check: "npwp_status IN (#{@npwp_statuses})"
           )

    create constraint(:employee_tax_profiles, :employee_tax_profiles_amounts_non_negative,
             check:
               "opening_gross >= 0 AND opening_pph21 >= 0 AND " <>
                 "opening_employee_contributions >= 0 AND opening_zakat >= 0 AND " <>
                 "annual_zakat >= 0 AND opening_months >= 0 AND opening_months <= 12"
           )

    create table(:employee_tax_profile_history) do
      add :tax_profile_id, references(:employee_tax_profiles, on_delete: :delete_all), null: false

      add :actor_id, references(:users, on_delete: :nilify_all)
      add :action, :string, null: false
      add :detail, :text
      add :reason, :text

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:employee_tax_profile_history, [:tax_profile_id, :inserted_at])

    alter table(:payslips) do
      add :tax_gross_amount, :bigint
      add :pph21_calculated, :bigint
      add :pph21_method, :string
      add :ter_category, :string
      add :ter_rate_bp, :integer
      add :pph21_override, :boolean, null: false, default: false
      add :tax_final_period, :boolean, null: false, default: false
      add :tax_ptkp_status, :string
      add :tax_class, :string
      add :tax_npwp_surcharge, :boolean, null: false, default: false
      # Snapshot rekonsiliasi masa terakhir (nullable, hanya terisi
      # pada metode rekonsiliasi).
      add :tax_annual_gross, :bigint
      add :tax_position_cost, :bigint
      add :tax_employee_contributions, :bigint
      add :tax_zakat, :bigint
      add :tax_ptkp_amount, :bigint
      add :tax_pkp, :bigint
      add :tax_annual_pph21, :bigint
      add :tax_previously_withheld, :bigint
      add :tax_months_worked, :integer
      add :tax_opening_included, :boolean, null: false, default: false
    end

    # Slip lama: manual, nominal tidak diubah/dihitung ulang (§8).
    execute("UPDATE payslips SET pph21_method = 'manual_lama' WHERE pph21_method IS NULL")

    create constraint(:payslips, :payslips_pph21_method_valid,
             check: "pph21_method IS NULL OR pph21_method IN (#{@methods})"
           )

    create constraint(:payslips, :payslips_ter_category_valid,
             check: "ter_category IS NULL OR ter_category IN ('A', 'B', 'C')"
           )

    # PPh 21 negatif hanya pengembalian kelebihan potong hasil
    # rekonsiliasi masa terakhir (§5.3).
    create constraint(:payslips, :payslips_pph21_negative_only_reconciliation,
             check: "pph21_amount >= 0 OR pph21_method = 'rekonsiliasi'"
           )

    execute("""
    INSERT INTO role_permissions (role_id, permission, inserted_at, updated_at)
    SELECT r.id, 'payroll.tax', now(), now()
    FROM roles r
    WHERE r.slug IN ('system_admin', 'hr')
    ON CONFLICT (role_id, permission) DO NOTHING
    """)
  end

  def down do
    execute("DELETE FROM role_permissions WHERE permission = 'payroll.tax'")

    drop constraint(:payslips, :payslips_pph21_negative_only_reconciliation)
    drop constraint(:payslips, :payslips_ter_category_valid)
    drop constraint(:payslips, :payslips_pph21_method_valid)

    alter table(:payslips) do
      remove :tax_gross_amount
      remove :pph21_calculated
      remove :pph21_method
      remove :ter_category
      remove :ter_rate_bp
      remove :pph21_override
      remove :tax_final_period
      remove :tax_ptkp_status
      remove :tax_class
      remove :tax_npwp_surcharge
      remove :tax_annual_gross
      remove :tax_position_cost
      remove :tax_employee_contributions
      remove :tax_zakat
      remove :tax_ptkp_amount
      remove :tax_pkp
      remove :tax_annual_pph21
      remove :tax_previously_withheld
      remove :tax_months_worked
      remove :tax_opening_included
    end

    drop table(:employee_tax_profile_history)
    drop table(:employee_tax_profiles)
  end
end
