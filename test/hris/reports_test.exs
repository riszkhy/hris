defmodule Hris.ReportsTest do
  use Hris.DataCase, async: false

  import Hris.AttendanceFixtures
  import Hris.EmployeesFixtures
  import Hris.LeaveFixtures
  import Hris.OvertimeFixtures
  import Hris.PayrollFixtures

  alias Hris.{Attendance, Authorization, Leave, Payroll, Repo, Reports, Roles, Setting}
  alias Hris.Leave.Balance
  alias Hris.Reports.{Csv, Dataset, ExportLog, Pdf, Xlsx}

  defp hr_user, do: user_with_role_fixture("hr")

  defp build(report, params, user \\ hr_user()) do
    Reports.build_file(report, params, user)
  end

  describe "permission baru (Sprint 11)" do
    test "43 permission (41 s.d. Sprint 21 + payroll.approve/rates Sprint 22), HR bawaan dapat export + export payroll, atasan/karyawan tidak" do
      assert length(Authorization.permission_keys()) == 43
      assert "reports.export" in Authorization.permission_keys()
      assert "reports.export_payroll" in Authorization.permission_keys()

      hr = hr_user()
      assert Authorization.can?(hr, "reports.export")
      assert Authorization.can?(hr, "reports.export_payroll")

      refute Authorization.can?(user_with_role_fixture("atasan"), "reports.export")
      refute Authorization.can?(user_with_role_fixture("karyawan"), "reports.export")
    end

    test "migrasi menyisipkan permission ke role HR lama, custom tidak berubah" do
      admin = user_with_role_fixture("system_admin")
      Roles.seed_builtin!()

      {:ok, custom} =
        Setting.create_role(admin, %{"name" => "Lihat Saja", "slug" => "lihat_saja"})

      {:ok, _custom} = Setting.set_role_permissions(admin, custom, ["attendance.view"])

      # Simulasikan database live sebelum Sprint 11: role ada, dua
      # permission baru belum ada, tabel audit belum ada.
      migration = Hris.Repo.Migrations.CreateReportExportLogs

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261221150000_create_report_export_logs.exs",
          File.cwd!()
        )
      end

      # Runner langsung (proses test) supaya sandbox tetap berlaku;
      # Ecto.Migrator menjalankan task terpisah di luar sandbox.
      run_migration = fn direction, operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_221_150_000,
          migration,
          direction,
          operation,
          operation,
          log: false
        )
      end

      run_migration.(:forward, :down)

      hr_before = Roles.get_role_by_slug!("hr")
      refute "reports.export" in Enum.map(hr_before.permissions, & &1.permission)

      run_migration.(:forward, :up)

      hr_after = Roles.get_role_by_slug!("hr")
      permissions = Enum.map(hr_after.permissions, & &1.permission)
      assert "reports.export" in permissions
      assert "reports.export_payroll" in permissions

      admin_role = Roles.get_role_by_slug!("system_admin")
      assert "reports.export" in Enum.map(admin_role.permissions, & &1.permission)

      custom_after = Roles.get_role_by_slug!("lihat_saja")
      assert Enum.map(custom_after.permissions, & &1.permission) == ["attendance.view"]
      assert Repo.aggregate(ExportLog, :count) == 0
    end
  end

  describe "laporan absensi (UAT-12)" do
    test "baris sama dengan rekap layar untuk filter yang sama, tanpa GPS/selfie key" do
      %{employee: employee} = employee_with_pagi_shift()
      attendance = check_in_fixture(employee)

      params = %{
        "format" => "csv",
        "date_from" => "2026-12-14",
        "date_to" => "2026-12-14"
      }

      assert {:ok, file} = build("absensi", params)
      [dataset] = file.datasets
      assert Dataset.row_count(dataset) == 1

      recap = Attendance.list_recap(date: ~D[2026-12-14])
      assert length(recap) == 1
      assert hd(recap).id == attendance.id

      [row] = dataset.rows
      assert Enum.at(row, 0) == employee.employee_code
      assert Enum.at(row, 7) == "Tepat Waktu"
      assert Enum.at(row, 10) == "Ya"

      csv = file.binary
      assert String.starts_with?(csv, "\uFEFF")
      assert csv =~ "Kode Karyawan,Nama,Departemen,Tanggal,Shift"
      refute csv =~ "-7.75"
      refute csv =~ "110.37"
      refute csv =~ attendance.selfie_key
      assert file.file_name =~ ~r/^hris-absensi-2026-12-14_2026-12-14-\d{8}-\d{4}\.csv$/
    end

    test "rentang lebih dari 366 hari dan tanggal terbalik ditolak" do
      assert {:error, message} =
               build("absensi", %{
                 "format" => "csv",
                 "date_from" => "2025-01-01",
                 "date_to" => "2026-12-31"
               })

      assert message =~ "366"

      assert {:error, message} =
               build("absensi", %{
                 "format" => "csv",
                 "date_from" => "2026-12-14",
                 "date_to" => "2026-12-01"
               })

      assert message =~ "sebelum tanggal mulai"
    end
  end

  describe "laporan lembur" do
    test "pengajuan + ringkasan hanya disetujui, filter departemen berlaku" do
      dept = department_fixture()
      other_dept = department_fixture()
      employee = employee_fixture(%{department_id: dept.id})
      other = employee_fixture(%{department_id: other_dept.id})

      approved_overtime_fixture(employee, ~D[2026-12-15], ~T[16:00:00], ~T[18:00:00])

      overtime_request_fixture(employee, %{
        planned_start_at: Hris.OvertimeFixtures.jakarta_utc(~D[2026-12-15], ~T[19:00:00]),
        planned_end_at: Hris.OvertimeFixtures.jakarta_utc(~D[2026-12-15], ~T[20:00:00])
      })

      approved_overtime_fixture(other, ~D[2026-12-15], ~T[16:00:00], ~T[17:00:00])

      assert {:ok, file} =
               build("lembur", %{
                 "format" => "xlsx",
                 "month" => "2026-12",
                 "department_id" => Integer.to_string(dept.id)
               })

      [pengajuan, ringkasan] = file.datasets
      assert Dataset.row_count(pengajuan) == 2
      assert Dataset.row_count(ringkasan) == 1
      [row] = ringkasan.rows
      assert Enum.at(row, 4) == 120
      assert Enum.at(row, 5) == 2.0
      assert binary_part(file.binary, 0, 2) == "PK"
    end

    test "CSV tanpa dataset ditolak dengan pilihan dataset" do
      assert {:error, message} = build("lembur", %{"format" => "csv", "month" => "2026-12"})
      assert message =~ "pengajuan"
      assert message =~ "ringkasan"
    end
  end

  describe "laporan cuti + saldo" do
    test "saldo baca-saja: export tidak membuat baris saldo, Harian TBD, bawaan hangus" do
      employee = employee_fixture()
      harian = employee_fixture(%{status: "harian"})
      expired = employee_fixture()

      balance_fixture(expired, %{
        year: 2027,
        carryover_days: 5,
        carryover_expires_on: ~D[2027-06-30],
        carryover_used_days: 1,
        used_days: 2
      })

      before = Repo.aggregate(Balance, :count)

      assert {:ok, file} =
               build("cuti", %{"format" => "csv", "dataset" => "saldo", "year" => "2027"})

      assert Repo.aggregate(Balance, :count) == before

      [dataset] = file.datasets
      rows = Map.new(dataset.rows, &{Enum.at(&1, 0), &1})

      employee_row = rows[employee.employee_code]
      assert Enum.at(employee_row, 5) == 12
      assert Enum.at(employee_row, 13) == "Saldo belum dibuat sistem"

      harian_row = rows[harian.employee_code]
      assert Enum.at(harian_row, 5) == nil
      assert Enum.at(harian_row, 13) == "Hak cuti Harian TBD (OI-09)"

      # list_balance_rows dengan today sesudah hangus: sisa bawaan 0.
      [expired_row] =
        Leave.list_balance_rows(2027, today: ~D[2027-07-01])
        |> Enum.filter(&(&1.employee.id == expired.id))

      assert expired_row.carryover_remaining == 0
      assert expired_row.total_remaining == 10
    end

    test "pengajuan cuti rentang tumpang tindih dan penanda surat dokter" do
      employee = employee_fixture()
      leave_request_fixture(employee)

      assert {:ok, file} =
               build("cuti", %{
                 "format" => "csv",
                 "dataset" => "pengajuan",
                 "date_from" => "2027-03-03",
                 "date_to" => "2027-03-10",
                 "year" => "2027"
               })

      [dataset] = file.datasets
      assert Dataset.row_count(dataset) == 1
      [row] = dataset.rows
      assert Enum.at(row, 3) == "Cuti tahunan"
      assert Enum.at(row, 16) == "Tidak"
    end
  end

  describe "laporan payroll (UAT-14 dataset)" do
    test "rincian slip + TOTAL + belum ada slip, run draf berlabel" do
      employee = employee_fixture()
      salary_config_fixture(employee)
      missing = employee_fixture(%{name: "Belum Lengkap"})

      {:ok, run} = Payroll.create_run(2026, 12, nil)
      {:ok, _run} = Payroll.generate_payslips(run, nil)

      assert {:ok, file} =
               build("payroll", %{"format" => "xlsx", "run_id" => Integer.to_string(run.id)})

      [slip, belum] = file.datasets
      assert Dataset.row_count(slip) == 1
      assert slip.total_row |> Enum.at(1) == "TOTAL"
      [row] = slip.rows
      assert Enum.at(slip.total_row, 25) == Enum.at(row, 25)
      assert Enum.at(row, 5) == 4_300_000

      assert Dataset.row_count(belum) == 1
      assert belum.rows |> hd() |> Enum.at(0) == missing.employee_code
      assert file.file_name =~ "draf"
    end

    test "run tidak ada ditolak rapi" do
      assert {:error, message} = build("payroll", %{"format" => "csv", "dataset" => "slip"})
      assert message =~ "wajib"

      assert {:error, message} =
               build("payroll", %{"format" => "csv", "dataset" => "slip", "run_id" => "999999"})

      assert message =~ "tidak ditemukan"
    end
  end

  describe "laporan karyawan + Harian 21" do
    test "karyawan tanpa gaji/email, filter aktif" do
      active = employee_fixture(%{name: "Aktif Uji"})
      employee_fixture(%{name: "Nonaktif Uji", active: false})
      salary_config_fixture(active)

      assert {:ok, file} = build("karyawan", %{"format" => "csv", "active" => "true"})
      [dataset] = file.datasets
      labels = Enum.map(dataset.columns, & &1.label)
      refute Enum.any?(labels, &(&1 =~ "Gaji"))
      refute Enum.any?(labels, &(&1 =~ "Email"))
      assert Enum.map(dataset.rows, &Enum.at(&1, 1)) == ["Aktif Uji"]
      refute file.binary =~ "4300000"
    end

    test "Harian 21 ambang sama panel" do
      employee = employee_fixture(%{status: "harian"})
      attendance_days_fixture(employee, month_days(2026, 12, 17))

      assert {:ok, file} = build("harian21", %{"format" => "pdf", "month" => "2026-12"})
      [dataset] = file.datasets
      [row] = dataset.rows
      assert Enum.at(row, 4) == 17
      assert Enum.at(row, 7) == "Mendekati batas"
      assert binary_part(file.binary, 0, 4) == "%PDF"
    end
  end

  describe "formatter" do
    defp sample_dataset do
      %Dataset{
        key: "absensi",
        sheet_name: "Absensi",
        columns:
          Dataset.columns([
            {"Nama", :text, 26},
            {"Gaji", :money, 15},
            {"Tanggal", :date, 13},
            {"Catatan", :text, 30}
          ]),
        rows: [
          ["=SUM(A1:A2)", 4_300_000, ~D[2026-12-21], "koma, kutip \"x\"\nbaris baru"],
          ["José — ünïcode", 0, nil, "@mention"]
        ]
      }
    end

    test "CSV BOM, CRLF, quoting, pengaman formula" do
      csv = Csv.render(sample_dataset())
      assert String.starts_with?(csv, "\uFEFFNama,Gaji,Tanggal,Catatan\r\n")
      assert csv =~ "'=SUM(A1:A2),4300000,2026-12-21"
      assert csv =~ "'@mention"
      assert csv =~ "\"koma, kutip \"\"x\"\"\r\nbaris baru\""
    end

    test "XLSX zip valid, sheet + nilai + autofilter + sel angka" do
      binary = Xlsx.render([sample_dataset()])
      assert binary_part(binary, 0, 2) == "PK"
      {:ok, files} = :zip.unzip(binary, [:memory])
      names = Enum.map(files, fn {name, _} -> to_string(name) end)
      assert Enum.any?(names, &(&1 =~ "worksheets/sheet1.xml"))

      sheet_xml =
        files
        |> Enum.find(fn {name, _} -> to_string(name) =~ "sheet1.xml" end)
        |> elem(1)

      assert sheet_xml =~ "4300000"
      assert sheet_xml =~ "<autoFilter"
      assert sheet_xml =~ "pane"
    end

    test "PDF diawali %PDF, judul terbaca, non-ASCII aman" do
      binary =
        Pdf.render([sample_dataset()],
          title: "Laporan Absensi",
          orientation: :landscape,
          filter_summary: "Periode 01/12/2026 - 21/12/2026",
          downloaded_at: ~N[2026-12-21 14:30:00],
          actor: "hr@example.com",
          note: "Catatan uji"
        )

      assert binary_part(binary, 0, 4) == "%PDF"
      assert byte_size(binary) > 1_000
    end

    test "batas baris ditolak tanpa file" do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      rows =
        for i <- 1..(Reports.max_rows() + 1) do
          %{
            name: "Karyawan Batas #{i}",
            employee_code: "BATAS-#{i}",
            status: "tetap",
            hire_date: ~D[2026-12-01],
            active: true,
            inserted_at: now,
            updated_at: now
          }
        end

      rows
      |> Enum.chunk_every(1_000)
      |> Enum.each(&Repo.insert_all(Hris.Employees.Employee, &1))

      assert {:error, message} = build("karyawan", %{"format" => "csv"})
      assert message =~ "melebihi batas"
    end
  end

  describe "audit unduhan" do
    test "log_export! menulis baris per dataset dengan row_count" do
      user = hr_user()
      employee_fixture()

      assert {:ok, file} = build("karyawan", %{"format" => "csv"}, user)
      assert [%ExportLog{} = log] = Reports.log_export!(user, file)
      assert log.report == "karyawan"
      assert log.format == "csv"
      assert log.row_count == 1
      assert log.file_name == file.file_name
      assert [%ExportLog{actor: %{email: email}}] = Reports.list_export_logs()
      assert email == user.email
    end
  end
end
