defmodule Hris.OvertimeTest do
  use Hris.DataCase, async: false

  import Hris.EmployeesFixtures
  import Hris.OvertimeFixtures

  alias Hris.Overtime
  alias Hris.Overtime.Request
  alias Hris.Repo

  setup do
    previous = Application.get_env(:hris, :overtime)
    Application.put_env(:hris, :overtime, monthly_cap_minutes: nil)
    on_exit(fn -> Application.put_env(:hris, :overtime, previous) end)
    :ok
  end

  describe "create_request/2" do
    test "dengan atasan langsung masuk menunggu_atasan dan snapshot atasan" do
      %{supervisor: supervisor, employee: employee} = supervisor_and_employee()

      assert {:ok, request} =
               Overtime.create_request(employee, valid_overtime_attributes())

      assert request.status == "menunggu_atasan"
      assert request.supervisor_id == supervisor.id
      assert Request.planned_minutes(request) == 120
      refute Request.without_supervisor?(request)
    end

    test "tanpa atasan langsung masuk menunggu_hr dengan penanda tanpa atasan" do
      employee = employee_fixture(%{name: "Tanpa Atasan"})

      assert {:ok, request} =
               Overtime.create_request(employee, valid_overtime_attributes())

      assert request.status == "menunggu_hr"
      assert Request.without_supervisor?(request)
      assert [%Request{id: id}] = Overtime.list_hr_queue()
      assert id == request.id
    end

    test "karyawan Harian dipaksa mode flat" do
      %{employee: employee} =
        supervisor_and_employee(%{employee: %{status: "harian"}})

      assert {:ok, request} =
               Overtime.create_request(
                 employee,
                 valid_overtime_attributes(%{rate_mode: "per_jam"})
               )

      assert request.rate_mode == "flat"
    end

    test "lembur menyeberang tengah malam durasinya benar" do
      %{employee: employee} = supervisor_and_employee()

      attrs =
        valid_overtime_attributes(%{
          planned_start_at: jakarta_utc(~D[2026-12-15], ~T[23:00:00]),
          planned_end_at: jakarta_utc(~D[2026-12-16], ~T[01:30:00])
        })

      assert {:ok, request} = Overtime.create_request(employee, attrs)
      assert Request.planned_minutes(request) == 150
    end

    test "jam selesai tidak setelah jam mulai ditolak" do
      %{employee: employee} = supervisor_and_employee()

      attrs =
        valid_overtime_attributes(%{
          planned_end_at: jakarta_utc(~D[2026-12-15], ~T[16:00:00])
        })

      assert {:error, changeset} = Overtime.create_request(employee, attrs)
      assert %{planned_end_at: [_ | _]} = errors_on(changeset)
    end

    test "pengajuan tumpang tindih ditolak, yang sudah ditolak tidak menghalangi" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      assert {:ok, first} = Overtime.create_request(employee, valid_overtime_attributes())

      overlapping =
        valid_overtime_attributes(%{
          planned_start_at: jakarta_utc(~D[2026-12-15], ~T[17:00:00]),
          planned_end_at: jakarta_utc(~D[2026-12-15], ~T[19:00:00])
        })

      assert {:error, :overlap} = Overtime.create_request(employee, overlapping)

      # Exclusion constraint database juga menolak insert langsung.
      assert_raise Ecto.ConstraintError, fn ->
        Repo.insert!(%Request{
          employee_id: employee.id,
          supervisor_id: supervisor.id,
          planned_start_at: overlapping.planned_start_at,
          planned_end_at: overlapping.planned_end_at,
          reason: "Tumpang tindih",
          rate_mode: "per_jam",
          day_type: "biasa",
          status: "menunggu_atasan"
        })
      end

      assert {:ok, _rejected} =
               Overtime.reject_supervisor(first, supervisor, supervisor_user, "Tidak perlu")

      assert {:ok, _second} = Overtime.create_request(employee, overlapping)
    end
  end

  describe "approval dua tahap (UAT-04)" do
    test "disetujui atasan masuk antrean HR, lalu disetujui HR terhitung total bulan" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()
      request = overtime_request_fixture(employee)

      assert Overtime.list_hr_queue() == []
      assert [%Request{id: queued_id}] = Overtime.list_supervisor_queue(supervisor.id)
      assert queued_id == request.id

      assert {:ok, request} = Overtime.approve_supervisor(request, supervisor, supervisor_user)
      assert request.status == "menunggu_hr"
      assert request.supervisor_decided_by_id == supervisor_user.id
      assert request.supervisor_decided_at

      assert [%Request{id: hr_queued_id}] = Overtime.list_hr_queue()
      assert hr_queued_id == request.id
      assert Overtime.list_supervisor_queue(supervisor.id) == []

      # Belum disetujui HR: belum terhitung total disetujui (UAT-03).
      assert Overtime.approved_monthly_minutes(employee.id, request.planned_start_at) == 0

      assert {:ok, request} = Overtime.approve_hr(request, hr_user)
      assert request.status == "disetujui"
      assert request.hr_decided_by_id == hr_user.id
      assert Overtime.approved_monthly_minutes(employee.id, request.planned_start_at) == 120
    end

    test "ditolak atasan tidak sampai ke antrean HR dan berakhir dengan alasan" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()
      request = overtime_request_fixture(employee)

      assert {:error, :rejection_reason_required} =
               Overtime.reject_supervisor(request, supervisor, supervisor_user, "  ")

      assert {:ok, request} =
               Overtime.reject_supervisor(request, supervisor, supervisor_user, "Stok cukup")

      assert request.status == "ditolak"
      assert request.rejection_reason == "Stok cukup"
      assert Overtime.list_hr_queue() == []
      assert {:error, :invalid_status} = Overtime.approve_hr(request, hr_user)
    end

    test "ditolak HR berakhir dengan alasan" do
      employee = employee_fixture(%{name: "Tanpa Atasan"})
      %{hr_user: hr_user} = hr_user_and_employee()
      request = overtime_request_fixture(employee)
      assert request.status == "menunggu_hr"

      assert {:error, :rejection_reason_required} = Overtime.reject_hr(request, hr_user, nil)

      assert {:ok, request} = Overtime.reject_hr(request, hr_user, "Anggaran habis")
      assert request.status == "ditolak"
      assert request.rejection_reason == "Anggaran habis"
      assert {:error, :invalid_status} = Overtime.approve_hr(request, hr_user)
    end

    test "atasan bukan bawahan langsungnya tidak bisa memutuskan dan tidak melihat antrean" do
      %{employee: employee} = supervisor_and_employee()
      %{supervisor: other_supervisor, supervisor_user: other_user} = supervisor_and_employee()
      request = overtime_request_fixture(employee)

      assert Overtime.list_supervisor_queue(other_supervisor.id) == []

      assert {:error, :not_supervisor} =
               Overtime.approve_supervisor(request, other_supervisor, other_user)
    end

    test "tidak bisa menyetujui pengajuan sendiri di tahap atasan maupun HR" do
      # Atasan yang mengajukan lembur untuk dirinya: snapshot atasannya
      # adalah atasan di atasnya, jadi ia bukan penentu tahap 1.
      %{supervisor: boss, supervisor_user: boss_user} = supervisor_and_employee()

      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee(%{supervisor: %{supervisor_id: boss.id}})

      own_request = overtime_request_fixture(supervisor)
      assert own_request.supervisor_id == boss.id

      assert {:error, :cannot_approve_own} =
               Overtime.approve_supervisor(own_request, supervisor, supervisor_user)

      assert {:ok, _} = Overtime.approve_supervisor(own_request, boss, boss_user)

      # HR yang mengajukan lembur sendiri butuh HR lain.
      %{hr_user: hr_user, hr_employee: hr_employee} = hr_user_and_employee()
      hr_request = overtime_request_fixture(hr_employee)
      assert hr_request.status == "menunggu_hr"
      assert {:error, :cannot_approve_own} = Overtime.approve_hr(hr_request, hr_user)
      assert {:error, :cannot_approve_own} = Overtime.reject_hr(hr_request, hr_user, "Sendiri")

      %{hr_user: other_hr_user} = hr_user_and_employee(%{name: "HR Lain"})
      assert {:ok, approved} = Overtime.approve_hr(hr_request, other_hr_user)
      assert approved.status == "disetujui"

      _ = employee
    end

    test "bukan peran HR tidak bisa approval tahap 2" do
      employee = employee_fixture(%{name: "Tanpa Atasan"})
      request = overtime_request_fixture(employee)
      karyawan_user = user_with_role_fixture("karyawan")

      assert {:error, :unauthorized} = Overtime.approve_hr(request, karyawan_user)
    end
  end

  describe "batas akumulasi per bulan (OI-05 konfigurasi)" do
    test "konfigurasi kosong tidak menegakkan apa-apa" do
      employee = employee_fixture(%{name: "Tanpa Atasan"})
      %{hr_user: hr_user} = hr_user_and_employee()

      assert Overtime.cap_status(employee.id, jakarta_utc(~D[2026-12-15], ~T[16:00:00]), 600) ==
               :not_configured

      request =
        overtime_request_fixture(employee, %{
          planned_end_at: jakarta_utc(~D[2026-12-15], ~T[23:00:00])
        })

      assert {:ok, _approved} = Overtime.approve_hr(request, hr_user)
    end

    test "terkonfigurasi: peringatan saat ajukan, penolakan keras saat approval HR" do
      Application.put_env(:hris, :overtime, monthly_cap_minutes: 180)

      employee = employee_fixture(%{name: "Tanpa Atasan"})
      %{hr_user: hr_user} = hr_user_and_employee()

      first = overtime_request_fixture(employee)
      assert {:ok, _} = Overtime.approve_hr(first, hr_user)

      # 120 menit disetujui; rencana 120 menit lagi melewati batas 180.
      second_attrs =
        valid_overtime_attributes(%{
          planned_start_at: jakarta_utc(~D[2026-12-16], ~T[16:00:00]),
          planned_end_at: jakarta_utc(~D[2026-12-16], ~T[18:00:00])
        })

      assert {:over_cap, info} =
               Overtime.cap_status(employee.id, second_attrs.planned_start_at, 120)

      assert info.cap_minutes == 180
      assert info.current_minutes == 120

      # Pengajuan tetap bisa dikirim (peringatan, bukan blokir).
      assert {:ok, second} = Overtime.create_request(employee, second_attrs)
      assert {:error, :over_monthly_cap} = Overtime.approve_hr(second, hr_user)

      # Bulan lain tidak ikut terhitung.
      assert Overtime.cap_status(employee.id, jakarta_utc(~D[2027-01-15], ~T[16:00:00]), 120) ==
               :ok
    end
  end

  describe "pemantauan 21 hari Harian (FR-01e)" do
    test "ambang mendekati/melewati/risiko konversi dari data absensi" do
      reference = ~D[2026-12-15]

      approaching = employee_fixture(%{name: "Harian Mendekati", status: "harian"})
      attendance_days_fixture(approaching, month_days(2026, 12, 17))

      over = employee_fixture(%{name: "Harian Melewati", status: "harian"})
      attendance_days_fixture(over, month_days(2026, 12, 21))
      attendance_days_fixture(over, month_days(2026, 11, 10))

      risk = employee_fixture(%{name: "Harian Risiko", status: "harian"})
      attendance_days_fixture(risk, month_days(2026, 12, 21))
      attendance_days_fixture(risk, month_days(2026, 11, 21))
      attendance_days_fixture(risk, month_days(2026, 10, 5))

      safe = employee_fixture(%{name: "Harian Aman", status: "harian"})
      attendance_days_fixture(safe, month_days(2026, 12, 3))

      # Bukan Harian tidak masuk panel.
      tetap = employee_fixture(%{name: "Tetap Banyak", status: "tetap"})
      attendance_days_fixture(tetap, month_days(2026, 12, 25))

      rows = Overtime.daily_monitoring(reference)
      by_id = Map.new(rows, &{&1.employee.id, &1})

      assert by_id[approaching.id].current_days == 17
      assert by_id[approaching.id].level == :approaching

      assert by_id[over.id].current_days == 21
      assert by_id[over.id].previous_days == 10
      assert by_id[over.id].level == :over

      assert by_id[risk.id].current_days == 21
      assert by_id[risk.id].previous_days == 21
      assert by_id[risk.id].two_months_ago_days == 5
      assert by_id[risk.id].level == :conversion_risk

      assert by_id[safe.id].level == :ok
      refute Map.has_key?(by_id, tetap.id)
    end
  end

  describe "riwayat & total HR" do
    test "filter status/bulan/departemen dan total disetujui per karyawan" do
      department = department_fixture()
      employee = employee_fixture(%{name: "Tanpa Atasan", department_id: department.id})
      %{hr_user: hr_user} = hr_user_and_employee()

      request = overtime_request_fixture(employee)
      assert {:ok, _} = Overtime.approve_hr(request, hr_user)

      assert [%Request{id: id}] =
               Overtime.list_requests(
                 status: "disetujui",
                 month: "2026-12",
                 department_id: department.id
               )

      assert id == request.id
      assert Overtime.list_requests(status: "ditolak", month: "2026-12") == []
      assert Overtime.list_requests(month: "2026-11") == []

      assert [%{employee: total_employee, minutes: 120}] =
               Overtime.approved_totals_by_employee("2026-12")

      assert total_employee.id == employee.id
    end
  end
end
