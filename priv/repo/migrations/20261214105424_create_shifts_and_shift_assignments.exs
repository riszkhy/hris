defmodule Hris.Repo.Migrations.CreateShiftsAndShiftAssignments do
  use Ecto.Migration

  def up do
    # Dibutuhkan exclusion constraint penugasan (employee_id WITH =).
    execute("CREATE EXTENSION IF NOT EXISTS btree_gist")

    create table(:shifts) do
      add :name, :string, null: false
      # produksi | non_shift. Jam non-shift masih TBD (OI-02), jadi
      # start_time/end_time boleh kosong khusus kind non_shift.
      add :kind, :string, null: false, default: "produksi"
      add :start_time, :time
      add :end_time, :time
      add :break_minutes, :integer, null: false, default: 60
      add :active, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    create unique_index(:shifts, [:name])
    create index(:shifts, [:kind])
    create index(:shifts, [:active])

    create constraint(:shifts, :shifts_kind_must_be_valid,
             check: "kind IN ('produksi', 'non_shift')"
           )

    create constraint(:shifts, :shifts_produksi_requires_times,
             check: "kind <> 'produksi' OR (start_time IS NOT NULL AND end_time IS NOT NULL)"
           )

    create constraint(:shifts, :shifts_break_minutes_non_negative, check: "break_minutes >= 0")

    create table(:shift_assignments) do
      add :employee_id, references(:employees, on_delete: :delete_all), null: false
      # Shift yang sudah dipakai penugasan tidak dihapus, hanya
      # dinonaktifkan (ditegakkan juga di context).
      add :shift_id, references(:shifts, on_delete: :restrict), null: false
      add :effective_from, :date, null: false
      # Kosong = berlaku sampai diganti/ditutup.
      add :effective_until, :date
      add :note, :string

      timestamps(type: :utc_datetime)
    end

    create index(:shift_assignments, [:employee_id])
    create index(:shift_assignments, [:shift_id])
    create index(:shift_assignments, [:effective_from])

    create constraint(:shift_assignments, :shift_assignments_until_not_before_from,
             check: "effective_until IS NULL OR effective_until >= effective_from"
           )

    # Satu karyawan tidak boleh punya dua penugasan yang periodenya
    # tumpang tindih. effective_until kosong = tak berujung (infinity).
    execute("""
    ALTER TABLE shift_assignments
    ADD CONSTRAINT shift_assignments_no_overlap
    EXCLUDE USING gist (
      employee_id WITH =,
      daterange(effective_from, COALESCE(effective_until, 'infinity'::date), '[]') WITH &&
    )
    """)
  end

  def down do
    drop table(:shift_assignments)
    drop table(:shifts)
    # Extension btree_gist sengaja tidak di-drop: bisa dipakai objek lain.
  end
end
