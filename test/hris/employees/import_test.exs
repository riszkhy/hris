defmodule Hris.Employees.ImportTest do
  @moduledoc """
  Test impor karyawan CSV (Sprint 8). Semua CSV di sini data uji
  berlabel CONTOH/TEST, bukan data perusahaan.
  """
  use Hris.DataCase

  import Hris.EmployeesFixtures

  alias Hris.Employees
  alias Hris.Employees.{Department, Employee, Import, Position}

  @header "employee_code,name,department,position,status,hire_date,probation_until,contract_until,supervisor_code,email"

  defp csv(rows), do: Enum.join([@header | rows], "\n") <> "\n"

  describe "template_csv/0" do
    test "hanya baris header, tanpa baris contoh" do
      assert Import.template_csv() == @header <> "\r\n"
      assert Import.headers() == String.split(@header, ",")
    end
  end

  describe "parse_csv/1 (parser murni)" do
    test "field berkuotasi: koma, kuotasi ganda, baris baru di dalam kuotasi" do
      content =
        @header <>
          "\n" <>
          ~s(TEST-001,"Sari, S.Pd",Produksi,"Operator ""Senior""",tetap,2026-01-05,,,,"sari@contoh.id") <>
          "\n" <>
          "TEST-002,\"Baris\nBaru\",Produksi,Operator,harian,2026-01-06,,,,\n"

      assert {:ok, [_header, row1, row2]} = Import.parse_csv(content)
      assert row1.row_number == 2
      assert Enum.at(row1.values, 1) == "Sari, S.Pd"
      assert Enum.at(row1.values, 3) == ~s(Operator "Senior")
      # Record kedua mulai di baris fisik 3 walau field-nya dua baris.
      assert row2.row_number == 3
      assert Enum.at(row2.values, 1) == "Baris\nBaru"
    end

    test "CRLF dan BOM UTF-8 dari Excel" do
      content =
        <<0xEF, 0xBB, 0xBF>> <>
          @header <>
          "\r\nTEST-001,Nama Uji,Produksi,Operator,tetap,2026-01-05,,,,\r\n"

      assert {:ok, preview} = Import.preview(content)
      assert preview.total == 1
      assert preview.new_count == 1
    end

    test "kuotasi tidak tertutup adalah error file" do
      assert {:error, [message]} = Import.preview(@header <> "\nTEST-001,\"tidak tertutup\n")
      assert message =~ "kuotasi"
    end
  end

  describe "preview/1 (dry-run)" do
    test "tidak menulis apa pun ke database" do
      content =
        csv([
          "TEST-001,Nama Uji,Dept Baru,Jabatan Baru,tetap,2026-01-05,2026-04-05,,,uji@contoh.id"
        ])

      assert {:ok, preview} = Import.preview(content)
      assert preview.new_count == 1
      assert [%{notes: notes}] = preview.rows
      assert Enum.any?(notes, &(&1 =~ "departemen baru"))
      assert Enum.any?(notes, &(&1 =~ "jabatan baru"))

      assert Repo.aggregate(Employee, :count) == 0
      assert Repo.aggregate(Department, :count) == 0
      assert Repo.aggregate(Position, :count) == 0
    end

    test "header salah: kolom tak dikenal, kolom wajib hilang, header ganda" do
      assert {:error, errors} = Import.preview("employee_code,name,kolom_asing\nA,B,C\n")
      assert Enum.any?(errors, &(&1 =~ "kolom tidak dikenal"))
      assert Enum.any?(errors, &(&1 =~ "kolom wajib tidak ada"))

      assert {:error, errors} =
               Import.preview("employee_code,employee_code,name,status,hire_date\n")

      assert Enum.any?(errors, &(&1 =~ "header ganda"))
      assert {:error, _} = Import.preview("")
    end

    test "kolom opsional boleh tidak ada; urutan header bebas" do
      content = "name,hire_date,status,employee_code\nNama Uji,05/01/2026,TETAP,TEST-001\n"

      assert {:ok, preview} = Import.preview(content)
      assert preview.new_count == 1
      assert [%{attrs: %{hire_date: ~D[2026-01-05], status: "tetap"}}] = preview.rows
    end

    test "baris invalid dilaporkan dengan nomor baris dan alasan" do
      content =
        csv([
          "TEST-001,,Produksi,Operator,tetap,2026-01-05,,,,",
          "TEST-002,Nama Uji,Produksi,Operator,pegawai,2026-01-05,,,,",
          "TEST-003,Nama Uji,Produksi,Operator,kontrak,2026-13-40,2026-04-05,,,",
          "TEST-004,Nama Uji,Produksi,Operator,kontrak,2026-01-05,2026-04-05,,,",
          "TEST-005,Nama Uji,Produksi,Operator,tetap,2026-01-05,,2027-01-05,,",
          "TEST-006,Nama Uji,Produksi,Operator,tetap,bukan-tanggal,,,,",
          "TEST-007,Nama Uji,Produksi,Operator,tetap,2026-01-05,,,TEST-007,",
          ",Tanpa Kode,Produksi,Operator,tetap,2026-01-05,,,,"
        ])

      assert {:ok, preview} = Import.preview(content)
      assert preview.total == 8
      assert preview.error_count == 8
      assert preview.valid_count == 0

      by_row = Map.new(preview.rows, &{&1.row_number, &1})
      assert Enum.any?(by_row[2].errors, &(&1 =~ "name wajib"))
      assert Enum.any?(by_row[3].errors, &(&1 =~ "status harus"))
      assert Enum.any?(by_row[4].errors, &(&1 =~ "hire_date tidak valid"))
      # Probation untuk Kontrak ditolak changeset yang sama dengan UI.
      assert Enum.any?(by_row[5].errors, &(&1 =~ "probation"))
      assert Enum.any?(by_row[6].errors, &(&1 =~ "contract_until"))
      assert Enum.any?(by_row[7].errors, &(&1 =~ "hire_date tidak valid"))
      assert Enum.any?(by_row[8].errors, &(&1 =~ "supervisor_code"))
      assert Enum.any?(by_row[9].errors, &(&1 =~ "employee_code wajib"))
    end

    test "duplikat di database dan di dalam file ditandai" do
      employee_fixture(%{employee_code: "TEST-001"})

      content =
        csv([
          "TEST-001,Nama Lama,Produksi,Operator,tetap,2026-01-05,,,,",
          "TEST-002,Nama Baru,Produksi,Operator,tetap,2026-01-05,,,,",
          "TEST-002,Nama Baru Lagi,Produksi,Operator,tetap,2026-01-05,,,,"
        ])

      assert {:ok, preview} = Import.preview(content)
      assert preview.new_count == 1
      assert preview.duplicate_count == 2
      assert Enum.map(preview.rows, & &1.status) == [:duplicate, :valid, :duplicate]
    end

    test "peringatan: atasan tak dikenal dan email tanpa akun" do
      content =
        csv([
          "TEST-001,Nama Uji,Produksi,Operator,tetap,2026-01-05,,,TIDAK-ADA,tanpa-akun@contoh.id"
        ])

      assert {:ok, preview} = Import.preview(content)
      assert preview.new_count == 1
      assert [%{warnings: warnings}] = preview.rows
      assert Enum.any?(warnings, &(&1 =~ "supervisor_code TIDAK-ADA tidak ditemukan"))
      assert Enum.any?(warnings, &(&1 =~ "tidak ada akun login"))
    end
  end

  describe "import/2" do
    test "impor valid: departemen/jabatan dibuat, atasan pass kedua (baris sesudahnya)" do
      content =
        csv([
          "TEST-001,Bawahan Uji,Produksi,Operator,tetap,2026-01-05,2026-04-05,,TEST-002,",
          "TEST-002,Atasan Uji,Produksi,Supervisor,kontrak,05/06/2025,,2026-06-04,,"
        ])

      assert {:ok, result} = Import.import(content, :skip)
      assert result.created == 2
      assert result.failed == 0

      bawahan =
        Repo.get_by!(Employee, employee_code: "TEST-001")
        |> Repo.preload([:department, :position, :supervisor])

      atasan = Repo.get_by!(Employee, employee_code: "TEST-002")

      assert bawahan.supervisor.id == atasan.id
      assert bawahan.department.name == "Produksi"
      assert bawahan.position.name == "Operator"
      assert bawahan.position.department_id == bawahan.department.id
      assert bawahan.probation_until == ~D[2026-04-05]
      assert atasan.hire_date == ~D[2025-06-05]
      assert atasan.contract_until == ~D[2026-06-04]
      # Departemen yang sama tidak dibuat dua kali.
      assert Repo.aggregate(Department, :count) == 1
    end

    test "jabatan bernama sama di departemen lain adalah jabatan terpisah" do
      content =
        csv([
          "TEST-001,Satu Uji,Produksi,Operator,tetap,2026-01-05,,,,",
          "TEST-002,Dua Uji,Gudang,Operator,tetap,2026-01-05,,,,",
          "TEST-003,Tiga Uji,produksi,operator,tetap,2026-01-05,,,,"
        ])

      assert {:ok, %{created: 3}} = Import.import(content, :skip)
      # Produksi/Gudang (case-insensitive: "produksi" = "Produksi").
      assert Repo.aggregate(Department, :count) == 2
      assert Repo.aggregate(Position, :count) == 2
    end

    test "baris gagal tidak membatalkan baris valid; laporan per baris" do
      content =
        csv([
          "TEST-001,Valid Uji,Produksi,Operator,tetap,2026-01-05,,,,",
          "TEST-002,Invalid Uji,Produksi,Operator,pegawai,2026-01-05,,,,"
        ])

      assert {:ok, result} = Import.import(content, :skip)
      assert result.created == 1
      assert result.failed == 1
      assert [%{outcome: :created}, %{outcome: :failed, errors: errors}] = result.rows
      assert Enum.any?(errors, &(&1 =~ "status"))
      assert Repo.get_by(Employee, employee_code: "TEST-001")
      refute Repo.get_by(Employee, employee_code: "TEST-002")
    end

    test "duplikat mode skip: data lama tidak diubah" do
      existing =
        employee_fixture(%{employee_code: "TEST-001", name: "Nama Lama", status: "tetap"})

      content =
        csv(["TEST-001,Nama Baru,Produksi,Operator,kontrak,2026-02-01,,2027-01-31,,"])

      assert {:ok, result} = Import.import(content, :skip)
      assert result.skipped == 1
      assert result.created == 0

      reloaded = Repo.get!(Employee, existing.id)
      assert reloaded.name == "Nama Lama"
      assert reloaded.status == "tetap"
    end

    test "duplikat mode update: timpa field CSV, kolom opsional kosong mempertahankan lama" do
      dept = department_fixture(%{name: "Produksi"})
      supervisor = employee_fixture(%{employee_code: "TEST-900"})

      existing =
        employee_fixture(%{
          employee_code: "TEST-001",
          name: "Nama Lama",
          status: "tetap",
          hire_date: ~D[2025-01-01],
          probation_until: ~D[2025-04-01],
          department_id: dept.id,
          supervisor_id: supervisor.id
        })

      # Status berubah ke kontrak; probation lama tidak sah -> dikosongkan.
      # Departemen/atasan kosong di CSV -> dipertahankan.
      content = csv(["TEST-001,Nama Baru,,,kontrak,2026-02-01,,2027-01-31,,"])

      assert {:ok, result} = Import.import(content, "update")
      assert result.updated == 1

      reloaded = Repo.get!(Employee, existing.id)
      assert reloaded.name == "Nama Baru"
      assert reloaded.status == "kontrak"
      assert reloaded.hire_date == ~D[2026-02-01]
      assert reloaded.contract_until == ~D[2027-01-31]
      assert reloaded.probation_until == nil
      assert reloaded.department_id == dept.id
      assert reloaded.supervisor_id == supervisor.id
    end

    test "duplikat di dalam file: skip melewati kemunculan kedua, update memakainya" do
      content =
        csv([
          "TEST-001,Nama Pertama,Produksi,Operator,tetap,2026-01-05,,,,",
          "TEST-001,Nama Kedua,Produksi,Operator,tetap,2026-01-05,,,,"
        ])

      assert {:ok, result} = Import.import(content, :skip)
      assert {result.created, result.skipped} == {1, 1}
      assert Repo.get_by!(Employee, employee_code: "TEST-001").name == "Nama Pertama"

      assert {:ok, result} = Import.import(content, :update)
      assert {result.created, result.updated, result.skipped} == {0, 2, 0}
      assert Repo.get_by!(Employee, employee_code: "TEST-001").name == "Nama Kedua"
      assert Repo.aggregate(Employee, :count) == 1
    end

    test "atasan yang sudah ada di database dan atasan tak dikenal (peringatan)" do
      supervisor = employee_fixture(%{employee_code: "TEST-900"})

      content =
        csv([
          "TEST-001,Bawahan Uji,Produksi,Operator,tetap,2026-01-05,,,TEST-900,",
          "TEST-002,Tanpa Atasan Uji,Produksi,Operator,tetap,2026-01-05,,,TIDAK-ADA,"
        ])

      assert {:ok, result} = Import.import(content, :skip)
      assert result.created == 2
      assert Repo.get_by!(Employee, employee_code: "TEST-001").supervisor_id == supervisor.id

      tanpa_atasan = Repo.get_by!(Employee, employee_code: "TEST-002")
      assert tanpa_atasan.supervisor_id == nil
      row = Enum.find(result.rows, &(&1.employee_code == "TEST-002"))
      assert Enum.any?(row.warnings, &(&1 =~ "tidak ditemukan"))
    end

    test "email mengaitkan akun yang sudah ada dan belum terhubung" do
      user = Hris.AccountsFixtures.user_fixture(%{email: "uji@contoh.id"})

      content =
        csv(["TEST-001,Nama Uji,Produksi,Operator,tetap,2026-01-05,,,,UJI@contoh.id"])

      assert {:ok, %{created: 1}} = Import.import(content, :skip)
      assert Repo.get_by!(Employee, employee_code: "TEST-001").user_id == user.id
    end

    test "email tanpa akun / sudah terhubung karyawan lain = peringatan, tetap terimpor" do
      user = Hris.AccountsFixtures.user_fixture(%{email: "terhubung@contoh.id"})
      employee_fixture(%{employee_code: "TEST-900", user_id: user.id})

      content =
        csv([
          "TEST-001,Tanpa Akun,Produksi,Operator,tetap,2026-01-05,,,,tidak-ada@contoh.id",
          "TEST-002,Akun Terhubung,Produksi,Operator,tetap,2026-01-05,,,,terhubung@contoh.id",
          "TEST-003,Email Rusak,Produksi,Operator,tetap,2026-01-05,,,,bukan-email"
        ])

      assert {:ok, result} = Import.import(content, :skip)
      assert result.created == 3
      assert result.failed == 0

      for code <- ["TEST-001", "TEST-002", "TEST-003"] do
        assert Repo.get_by!(Employee, employee_code: code).user_id == nil
      end

      warnings = Map.new(result.rows, &{&1.employee_code, &1.warnings})
      assert Enum.any?(warnings["TEST-001"], &(&1 =~ "tidak ada akun login"))
      assert Enum.any?(warnings["TEST-002"], &(&1 =~ "sudah terhubung ke karyawan TEST-900"))
      assert Enum.any?(warnings["TEST-003"], &(&1 =~ "formatnya tidak valid"))
    end

    test "file header saja: nol baris, bukan error" do
      assert {:ok, preview} = Import.preview(@header <> "\n")
      assert preview.total == 0
      assert {:ok, result} = Import.import(@header <> "\n", :skip)
      assert result.created == 0
      assert Employees.list_employees() == []
    end
  end
end
