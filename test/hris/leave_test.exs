defmodule Hris.LeaveTest do
  use Hris.DataCase, async: false

  import Hris.EmployeesFixtures
  import Hris.LeaveFixtures
  import Hris.OvertimeFixtures, only: [supervisor_and_employee: 0, hr_user_and_employee: 0]

  alias Hris.Leave
  alias Hris.Leave.{Balance, Request}
  alias Hris.Repo

  defp approve_fully(request, supervisor, supervisor_user, hr_user) do
    {:ok, request} = Leave.approve_supervisor(request, supervisor, supervisor_user)
    {:ok, request} = Leave.approve_hr(request, hr_user)
    request
  end

  describe "saldo & carryover (UAT-06)" do
    test "saldo baru jatah 12 hari tanpa bawaan" do
      employee = employee_fixture()
      assert {:ok, balance} = Leave.ensure_balance(employee, 2027)
      assert balance.entitlement_days == 12
      assert balance.carryover_days == 0
      assert balance.carryover_expires_on == nil
      # Idempoten: panggilan kedua baris yang sama.
      assert {:ok, ^balance} = Leave.ensure_balance(employee, 2027)
    end

    test "carryover dari sisa jatah tahun sebelumnya, hangus 30 Juni" do
      employee = employee_fixture()
      balance_fixture(employee, %{year: 2026, used_days: 4})

      assert {:ok, balance} = Leave.ensure_balance(employee, 2027)
      assert balance.carryover_days == 8
      assert balance.carryover_expires_on == ~D[2027-06-30]
    end

    test "carryover maks 12 hari, total tahun berikutnya maks 24" do
      employee = employee_fixture()
      balance_fixture(employee, %{year: 2026, used_days: 0})

      assert {:ok, summary} = Leave.balance_summary(employee, ~D[2027-01-15])
      assert summary.carryover_remaining == 12
      assert summary.entitlement_remaining == 12
      assert summary.total_remaining == 24
    end

    test "bawaan hangus lewat 30 Juni tidak lagi tersedia dan tidak dibawa lagi" do
      employee = employee_fixture()

      balance_fixture(employee, %{
        year: 2027,
        carryover_days: 8,
        carryover_expires_on: ~D[2027-06-30],
        carryover_used_days: 3,
        used_days: 10
      })

      assert {:ok, summary} = Leave.balance_summary(employee, ~D[2027-07-01])
      assert summary.carryover_expired?
      assert summary.carryover_remaining == 0
      assert summary.total_remaining == 2

      # Carryover 2028 hanya dari sisa jatah 2027 (12 - 10), bukan
      # sisa bawaan 5 hari yang sudah hangus.
      assert {:ok, balance_2028} = Leave.ensure_balance(employee, 2028)
      assert balance_2028.carryover_days == 2
    end

    test "bawaan masih tersedia tepat pada 30 Juni" do
      employee = employee_fixture()

      balance_fixture(employee, %{
        year: 2027,
        carryover_days: 8,
        carryover_expires_on: ~D[2027-06-30]
      })

      assert {:ok, summary} = Leave.balance_summary(employee, ~D[2027-06-30])
      refute summary.carryover_expired?
      assert summary.carryover_remaining == 8
    end

    test "pemotongan melewati tanggal hangus: bawaan dulu, sisanya jatah" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      balance_fixture(employee, %{
        year: 2027,
        carryover_days: 8,
        carryover_expires_on: ~D[2027-06-30]
      })

      request =
        leave_request_fixture(employee, %{
          start_date: ~D[2027-06-29],
          end_date: ~D[2027-07-03]
        })

      assert request.days == 5
      approved = approve_fully(request, supervisor, supervisor_user, hr_user)
      assert approved.carryover_days_used == 2
      assert approved.entitlement_days_used == 3

      balance = Repo.get_by!(Balance, employee_id: employee.id, year: 2027)
      assert balance.carryover_used_days == 2
      assert balance.used_days == 3
    end

    test "cuti setelah bawaan hangus tidak bisa memakai bawaan" do
      employee = employee_fixture()

      balance_fixture(employee, %{
        year: 2027,
        carryover_days: 8,
        carryover_expires_on: ~D[2027-06-30],
        used_days: 10
      })

      assert {:error, :insufficient_balance} =
               Leave.create_request(
                 employee,
                 valid_leave_attributes(%{start_date: ~D[2027-08-02], end_date: ~D[2027-08-04]})
               )
    end

    test "saldo tidak cukup ditolak saat pengajuan" do
      employee = employee_fixture()

      assert {:error, :insufficient_balance} =
               Leave.create_request(
                 employee,
                 valid_leave_attributes(%{start_date: ~D[2027-03-01], end_date: ~D[2027-03-13]})
               )
    end

    test "saldo diperiksa ulang saat approval final" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      first =
        leave_request_fixture(employee, %{start_date: ~D[2027-03-01], end_date: ~D[2027-03-08]})

      second =
        leave_request_fixture(employee, %{start_date: ~D[2027-04-01], end_date: ~D[2027-04-08]})

      _approved = approve_fully(first, supervisor, supervisor_user, hr_user)
      {:ok, second} = Leave.approve_supervisor(second, supervisor, supervisor_user)

      assert {:error, :insufficient_balance} = Leave.approve_hr(second, hr_user)
      assert Leave.get_request!(second.id).status == "menunggu_hr"
    end

    test "job rollover dan kedaluwarsa carryover" do
      employee = employee_fixture()
      balance_fixture(employee, %{year: 2026, used_days: 4})
      daily = employee_fixture(%{status: "harian"})

      assert {:ok, %{action: "rollover", year: 2027, created: created}} =
               Hris.Leave.Workers.Carryover.perform(%Oban.Job{
                 args: %{"action" => "rollover", "year" => 2027}
               })

      assert created >= 1
      assert Repo.get_by!(Balance, employee_id: employee.id, year: 2027).carryover_days == 8
      # Harian tidak dibuatkan saldo (hak cuti TBD OI-09).
      refute Repo.get_by(Balance, employee_id: daily.id, year: 2027)

      assert {:ok, %{action: "expire", expired_days: expired_days}} =
               Hris.Leave.Workers.Carryover.perform(%Oban.Job{
                 args: %{"action" => "expire", "today" => "2027-07-01"}
               })

      assert expired_days >= 8
    end
  end

  describe "alur approval per jenis (UAT-05)" do
    test "cuti tahunan atasan lalu HR, memotong saldo" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()
      request = leave_request_fixture(employee)
      assert request.status == "menunggu_atasan"
      assert request.supervisor_id == supervisor.id

      {:ok, request} = Leave.approve_supervisor(request, supervisor, supervisor_user)
      assert request.status == "menunggu_hr"
      assert request.supervisor_decided_by_id == supervisor_user.id

      {:ok, request} = Leave.approve_hr(request, hr_user)
      assert request.status == "disetujui"
      assert request.entitlement_days_used == 3

      assert {:ok, summary} = Leave.balance_summary(employee, ~D[2027-03-10])
      assert summary.entitlement_remaining == 9
    end

    test "izin mendadak cukup atasan, final tanpa HR, tanpa potong saldo" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      request =
        leave_request_fixture(employee, %{
          leave_type: "izin_mendadak",
          start_date: ~D[2027-03-01],
          end_date: ~D[2027-03-01]
        })

      {:ok, request} = Leave.approve_supervisor(request, supervisor, supervisor_user)
      assert request.status == "disetujui"
      assert Leave.list_hr_queue() == []

      assert {:ok, summary} = Leave.balance_summary(employee, ~D[2027-03-10])
      assert summary.total_remaining == 12
    end

    test "izin mendadak tanpa atasan diputuskan HR dengan penanda" do
      employee = employee_fixture()
      %{hr_user: hr_user} = hr_user_and_employee()

      request =
        leave_request_fixture(employee, %{
          leave_type: "izin_mendadak",
          start_date: ~D[2027-03-01],
          end_date: ~D[2027-03-01]
        })

      assert request.status == "menunggu_hr"
      assert Request.without_supervisor?(request)
      assert [%{id: id}] = Leave.list_hr_queue()
      assert id == request.id

      {:ok, request} = Leave.approve_hr(request, hr_user)
      assert request.status == "disetujui"
    end

    test "cuti sakit wajib surat dokter, tidak memotong saldo" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      assert {:error, :doctor_note_required} =
               Leave.create_request(
                 employee,
                 valid_leave_attributes(%{leave_type: "sakit"})
               )

      assert {:error, :doctor_note_invalid_type} =
               Leave.create_request(
                 employee,
                 valid_leave_attributes(%{
                   leave_type: "sakit",
                   attachment: %{binary: "teks", content_type: "text/plain"}
                 })
               )

      request =
        leave_request_fixture(employee, %{leave_type: "sakit", attachment: doctor_note()})

      assert request.attachment_key =~ "doctor-notes/"
      approved = approve_fully(request, supervisor, supervisor_user, hr_user)
      assert approved.status == "disetujui"
      assert approved.entitlement_days_used == 0

      assert {:ok, summary} = Leave.balance_summary(employee, ~D[2027-03-10])
      assert summary.total_remaining == 12
    end

    test "penolakan atasan mengakhiri pengajuan, tidak sampai HR" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      request = leave_request_fixture(employee)

      assert {:error, :rejection_reason_required} =
               Leave.reject_supervisor(request, supervisor, supervisor_user, " ")

      {:ok, request} =
        Leave.reject_supervisor(request, supervisor, supervisor_user, "Beban kerja tinggi")

      assert request.status == "ditolak"
      assert request.rejection_reason == "Beban kerja tinggi"
      assert Leave.list_hr_queue() == []
    end

    test "penolakan HR wajib alasan" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()
      request = leave_request_fixture(employee)
      {:ok, request} = Leave.approve_supervisor(request, supervisor, supervisor_user)

      assert {:error, :rejection_reason_required} = Leave.reject_hr(request, hr_user, nil)
      {:ok, request} = Leave.reject_hr(request, hr_user, "Dokumen belum lengkap")
      assert request.status == "ditolak"
    end
  end

  describe "blokir dan akses" do
    test "probation diblokir, kontrak tanpa probation bisa mengajukan" do
      probation_employee =
        employee_fixture(%{status: "tetap", probation_until: ~D[2027-02-28]})

      assert {:error, :in_probation} =
               Leave.create_request(
                 probation_employee,
                 valid_leave_attributes(),
                 ~D[2027-01-15]
               )

      # Setelah probation selesai bisa mengajukan.
      assert {:ok, _request} =
               Leave.create_request(
                 probation_employee,
                 valid_leave_attributes(),
                 ~D[2027-03-01]
               )

      contract_employee =
        employee_fixture(%{status: "kontrak", contract_until: ~D[2027-12-31]})

      assert {:ok, _request} =
               Leave.create_request(contract_employee, valid_leave_attributes(), ~D[2027-01-15])
    end

    test "karyawan Harian diblokir TBD OI-09" do
      daily = employee_fixture(%{status: "harian"})
      assert {:error, :daily_leave_tbd} = Leave.create_request(daily, valid_leave_attributes())
      assert {:error, :daily_leave_tbd} = Leave.ensure_balance(daily, 2027)
    end

    test "tumpang tindih ditolak context dan exclusion constraint database" do
      employee = employee_fixture()
      _request = leave_request_fixture(employee)

      assert {:error, :overlap} =
               Leave.create_request(
                 employee,
                 valid_leave_attributes(%{start_date: ~D[2027-03-03], end_date: ~D[2027-03-05]})
               )

      # Insert langsung melewati context tetap ditolak exclusion
      # constraint database (terpetakan jadi error changeset).
      assert {:error, changeset} =
               %Request{}
               |> Request.changeset(%{
                 employee_id: employee.id,
                 leave_type: "izin_mendadak",
                 start_date: ~D[2027-03-02],
                 end_date: ~D[2027-03-02],
                 days: 1,
                 reason: "Sisip langsung",
                 status: "menunggu_hr"
               })
               |> Repo.insert()

      assert %{start_date: [_message]} = errors_on(changeset)
    end

    test "tidak bisa menyetujui pengajuan sendiri, atasan lain ditolak" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user, hr_employee: hr_employee} = hr_user_and_employee()
      request = leave_request_fixture(employee)

      # Karyawan sendiri sebagai aktor atasan.
      assert {:error, :cannot_approve_own} =
               Leave.approve_supervisor(request, employee, supervisor_user)

      # Atasan yang bukan atasan langsung snapshot.
      other_supervisor = employee_fixture()

      assert {:error, :not_supervisor} =
               Leave.approve_supervisor(request, other_supervisor, supervisor_user)

      {:ok, request} = Leave.approve_supervisor(request, supervisor, supervisor_user)

      # Pengajuan HR sendiri butuh HR lain.
      hr_request =
        leave_request_fixture(hr_employee, %{
          start_date: ~D[2027-05-03],
          end_date: ~D[2027-05-04]
        })

      assert hr_request.status == "menunggu_hr"
      assert {:error, :cannot_approve_own} = Leave.approve_hr(hr_request, hr_user)
      assert {:error, :unauthorized} = Leave.approve_hr(request, supervisor_user)
    end

    test "tanggal tidak valid ditolak" do
      employee = employee_fixture()

      assert {:error, :invalid_dates} =
               Leave.create_request(
                 employee,
                 valid_leave_attributes(%{start_date: ~D[2027-03-05], end_date: ~D[2027-03-01]})
               )
    end
  end
end
