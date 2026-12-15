defmodule Hris.SchedulingTest do
  use Hris.DataCase, async: true

  alias Hris.Scheduling
  alias Hris.Scheduling.{Shift, ShiftAssignment}

  import Hris.EmployeesFixtures
  import Hris.SchedulingFixtures

  describe "seed shift produksi" do
    test "3 shift terkonfirmasi, istirahat 60 menit, efektif 7 jam, idempoten" do
      shifts = Scheduling.seed_production_shifts!()
      assert Enum.map(shifts, & &1.name) == ["Pagi", "Sore", "Malam"]

      for shift <- shifts do
        assert shift.kind == "produksi"
        assert shift.break_minutes == 60
        assert Shift.effective_minutes(shift) == 420
        assert Shift.effective_label(shift) == "7 jam"
      end

      [pagi, sore, malam] = shifts
      assert Shift.hours_label(pagi) == "07.00–15.00"
      assert Shift.hours_label(sore) == "15.00–23.00"
      assert Shift.hours_label(malam) == "23.00–07.00"
      refute Shift.crosses_midnight?(pagi)
      refute Shift.crosses_midnight?(sore)
      assert Shift.crosses_midnight?(malam)

      # Idempoten: seed ulang tidak menduplikat dan tidak mengubah.
      again = Scheduling.seed_production_shifts!()
      assert Enum.map(again, & &1.id) == Enum.map(shifts, & &1.id)
      assert length(Scheduling.list_shifts()) == 3
    end
  end

  describe "shift" do
    test "produksi wajib jam, non-shift boleh kosong (TBD OI-02)" do
      assert {:error, changeset} =
               Scheduling.create_shift(%{name: "Produksi Tanpa Jam", kind: "produksi"})

      assert %{start_time: [_], end_time: [_]} = errors_on(changeset)

      assert {:ok, non_shift} =
               Scheduling.create_shift(%{name: "Kantor", kind: "non_shift"})

      assert non_shift.start_time == nil
      assert Shift.hours_label(non_shift) == "Jam TBD (OI-02)"
      assert Shift.effective_minutes(non_shift) == nil
      refute Shift.crosses_midnight?(non_shift)
    end

    test "nama unik dan kind valid" do
      shift = shift_fixture(%{name: "Pagi Uji"})

      assert {:error, changeset} =
               Scheduling.create_shift(%{
                 name: "Pagi Uji",
                 kind: "produksi",
                 start_time: ~T[07:00:00],
                 end_time: ~T[15:00:00]
               })

      assert %{name: ["has already been taken"]} = errors_on(changeset)
      assert shift.name == "Pagi Uji"

      assert {:error, changeset} = Scheduling.create_shift(%{name: "Aneh", kind: "bebas"})
      assert %{kind: [_]} = errors_on(changeset)
    end

    test "kerja efektif shift menyeberang tengah malam" do
      malam =
        shift_fixture(%{name: "Malam Uji", start_time: ~T[23:00:00], end_time: ~T[07:00:00]})

      assert Shift.span_minutes(malam) == 480
      assert Shift.effective_minutes(malam) == 420
      assert Shift.crosses_midnight?(malam)
    end

    test "shift terpakai tidak bisa dihapus, hanya dinonaktifkan" do
      shift = shift_fixture()
      _assignment = assignment_fixture(%{shift: shift})

      assert {:error, :shift_in_use} = Scheduling.delete_shift(shift)
      assert {:ok, inactive} = Scheduling.deactivate_shift(shift)
      refute inactive.active
      assert Scheduling.list_shifts(active_only: true) == []

      unused = shift_fixture()
      assert {:ok, _} = Scheduling.delete_shift(unused)
    end
  end

  describe "penugasan" do
    test "buat penugasan dan baca penugasan aktif karyawan" do
      employee = employee_fixture()
      shift = shift_fixture()

      assert {:ok, assignment} =
               Scheduling.create_assignment(%{
                 employee_id: employee.id,
                 shift_id: shift.id,
                 effective_from: ~D[2026-12-01]
               })

      assert assignment.shift.id == shift.id

      assert Scheduling.assignment_for_employee_on(employee.id, ~D[2026-12-14]).id ==
               assignment.id

      assert Scheduling.assignment_for_employee_on(employee.id, ~D[2026-11-30]) == nil
      assert Scheduling.list_employees_without_active_shift(today: ~D[2026-12-14]) == []
    end

    test "karyawan tanpa penugasan tampil sebagai belum ada shift" do
      employee = employee_fixture(%{name: "Belum Dijadwalkan"})

      assert [%{id: id}] = Scheduling.list_employees_without_active_shift(today: ~D[2026-12-14])
      assert id == employee.id
    end

    test "periode tumpang tindih ditolak di context" do
      employee = employee_fixture()
      shift = shift_fixture()
      other = shift_fixture()

      assert {:ok, _} =
               Scheduling.create_assignment(%{
                 employee_id: employee.id,
                 shift_id: shift.id,
                 effective_from: ~D[2026-12-01],
                 effective_until: ~D[2026-12-31]
               })

      # Tumpang tindih sebagian.
      assert {:error, changeset} =
               Scheduling.create_assignment(%{
                 employee_id: employee.id,
                 shift_id: other.id,
                 effective_from: ~D[2026-12-15]
               })

      assert %{effective_from: [msg]} = errors_on(changeset)
      assert msg =~ "tumpang tindih"

      # Tepat sesudahnya tidak tumpang tindih.
      assert {:ok, _} =
               Scheduling.create_assignment(%{
                 employee_id: employee.id,
                 shift_id: other.id,
                 effective_from: ~D[2027-01-01]
               })

      # Karyawan lain pada periode sama boleh.
      colleague = employee_fixture()

      assert {:ok, _} =
               Scheduling.create_assignment(%{
                 employee_id: colleague.id,
                 shift_id: shift.id,
                 effective_from: ~D[2026-12-01]
               })
    end

    test "penugasan terbuka (tanpa selesai) menghalangi penugasan sesudahnya" do
      employee = employee_fixture()
      _open = assignment_fixture(%{employee: employee, effective_from: ~D[2026-12-01]})

      assert {:error, changeset} =
               Scheduling.create_assignment(%{
                 employee_id: employee.id,
                 shift_id: shift_fixture().id,
                 effective_from: ~D[2027-06-01]
               })

      assert %{effective_from: [_]} = errors_on(changeset)
    end

    test "tanggal selesai sebelum mulai ditolak" do
      assert {:error, changeset} =
               Scheduling.create_assignment(%{
                 employee_id: employee_fixture().id,
                 shift_id: shift_fixture().id,
                 effective_from: ~D[2026-12-10],
                 effective_until: ~D[2026-12-01]
               })

      assert %{effective_until: [_]} = errors_on(changeset)
    end

    test "ganti shift menutup penugasan lama, riwayat tetap ada" do
      employee = employee_fixture()
      pagi = shift_fixture(%{name: "Pagi Ganti"})

      sore =
        shift_fixture(%{name: "Sore Ganti", start_time: ~T[15:00:00], end_time: ~T[23:00:00]})

      assert {:ok, old} =
               Scheduling.create_assignment(%{
                 employee_id: employee.id,
                 shift_id: pagi.id,
                 effective_from: ~D[2026-12-01]
               })

      assert {:ok, new} =
               Scheduling.change_employee_shift(%{
                 employee_id: employee.id,
                 shift_id: sore.id,
                 effective_from: ~D[2027-01-01]
               })

      assert new.shift.id == sore.id
      closed = Scheduling.get_assignment!(old.id)
      assert closed.effective_until == ~D[2026-12-31]

      history = Scheduling.list_assignments_for_employee(employee.id)
      assert Enum.map(history, & &1.id) == [new.id, old.id]
      assert Scheduling.assignment_for_employee_on(employee.id, ~D[2026-12-15]).id == old.id
      assert Scheduling.assignment_for_employee_on(employee.id, ~D[2027-01-15]).id == new.id
    end

    test "ganti shift ditolak bila ada penugasan mulai sesudah tanggal baru" do
      employee = employee_fixture()
      shift = shift_fixture()

      assert {:ok, _future} =
               Scheduling.create_assignment(%{
                 employee_id: employee.id,
                 shift_id: shift.id,
                 effective_from: ~D[2027-02-01]
               })

      assert {:error, changeset} =
               Scheduling.change_employee_shift(%{
                 employee_id: employee.id,
                 shift_id: shift_fixture().id,
                 effective_from: ~D[2027-01-01]
               })

      assert %{effective_from: [msg]} = errors_on(changeset)
      assert msg =~ "tumpang tindih"
    end

    test "tutup penugasan" do
      assignment = assignment_fixture(%{effective_from: ~D[2026-12-01]})

      assert {:ok, closed} = Scheduling.close_assignment(assignment, ~D[2026-12-20])
      assert closed.effective_until == ~D[2026-12-20]

      assert {:error, changeset} = Scheduling.close_assignment(assignment, ~D[2026-11-01])
      assert %{effective_until: [_]} = errors_on(changeset)
    end

    test "daftar berjalan/mendatang dan riwayat, dengan filter" do
      dept = department_fixture()
      employee = employee_fixture(%{name: "Jadwal Uji", department_id: dept.id})
      shift = shift_fixture()

      past =
        assignment_fixture(%{
          employee: employee,
          shift: shift,
          effective_from: ~D[2026-11-01],
          effective_until: ~D[2026-11-30]
        })

      current =
        assignment_fixture(%{
          employee: employee,
          shift: shift,
          effective_from: ~D[2026-12-01]
        })

      assert [found] = Scheduling.list_current_assignments(today: ~D[2026-12-14])
      assert found.id == current.id

      assert [found_past] = Scheduling.list_past_assignments(today: ~D[2026-12-14])
      assert found_past.id == past.id

      assert [_] =
               Scheduling.list_current_assignments(
                 today: ~D[2026-12-14],
                 search: "jadwal uji",
                 department_id: dept.id,
                 shift_id: shift.id
               )

      assert [] =
               Scheduling.list_current_assignments(today: ~D[2026-12-14], search: "tidak ada")
    end

    test "penugasan berikutnya" do
      employee = employee_fixture()
      _current = assignment_fixture(%{employee: employee, effective_from: ~D[2026-12-01]})
      # Tutup yang berjalan lalu buat mendatang.
      current = Scheduling.assignment_for_employee_on(employee.id, ~D[2026-12-14])
      {:ok, _} = Scheduling.close_assignment(current, ~D[2026-12-31])

      future =
        assignment_fixture(%{employee: employee, effective_from: ~D[2027-01-01]})

      assert Scheduling.next_assignment_for_employee(employee.id, ~D[2026-12-14]).id == future.id
    end
  end

  describe "exclusion constraint database" do
    test "insert langsung tumpang tindih ditolak database" do
      employee = employee_fixture()
      shift = shift_fixture()
      _existing = assignment_fixture(%{employee: employee, shift: shift})

      assert_raise Ecto.ConstraintError, ~r/shift_assignments_no_overlap/, fn ->
        Repo.insert!(%ShiftAssignment{
          employee_id: employee.id,
          shift_id: shift.id,
          effective_from: ~D[2026-12-15]
        })
      end
    end
  end
end
