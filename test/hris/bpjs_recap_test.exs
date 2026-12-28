defmodule Hris.BpjsRecapTest do
  use Hris.DataCase, async: false

  import Ecto.Query

  import Hris.DocumentsFixtures,
    only: [pdf_file: 0, pdf_file: 1, user_with_permissions_fixture: 1]

  import Hris.EmployeesFixtures
  import Hris.PayrollFixtures

  alias Hris.{Authorization, Bpjs, Notifications, Payroll, Repo, Reports}
  alias Hris.Bpjs.{Recap, RecapHistory}
  alias Hris.Notifications.Notification
  alias Hris.Payroll.{Payslip, Run}
  alias Hris.Reports.ExportLog

  defp hr_user, do: user_with_role_fixture("hr")

  # Run + slip langsung di database dengan rincian BPJS diketahui
  # (angka uji): tetap dasar 4.750.000 rincian penuh, Harian
  # JKK+JKM saja, satu karyawan BPJS nol berperingatan toggle.
  defp run_with_slips!(status \\ "published", opts \\ []) do
    tetap = employee_fixture(%{name: "Tetap BPJS"})
    harian = employee_fixture(%{name: "Harian BPJS", status: "harian"})
    nol = employee_fixture(%{name: "Nol BPJS", status: "kontrak"})

    {:ok, run} =
      Payroll.create_run(
        Keyword.get(opts, :year, 2026),
        Keyword.get(opts, :month, 11),
        nil
      )

    slip = fn employee, attrs ->
      {:ok, payslip} =
        %Payslip{}
        |> Payslip.changeset(
          Map.merge(
            %{
              payroll_run_id: run.id,
              employee_id: employee.id,
              employee_status: employee.status,
              pph21_method: "ter_bulanan"
            },
            attrs
          )
        )
        |> Repo.insert()

      payslip
    end

    tetap_slip =
      slip.(tetap, %{
        bpjs_wage_base: 4_750_000,
        bpjs_kesehatan_employee: 47_500,
        bpjs_kesehatan_employer: 190_000,
        bpjs_jht_employee: 95_000,
        bpjs_jht_employer: 175_750,
        bpjs_jp_employee: 47_500,
        bpjs_jp_employer: 95_000,
        bpjs_jkk_employer: 11_400,
        bpjs_jkm_employer: 14_250,
        bpjs_employee_total: 190_000,
        bpjs_employer_total: 486_400
      })

    harian_slip =
      slip.(harian, %{
        bpjs_wage_base: 1_500_000,
        bpjs_jkk_employer: 3_600,
        bpjs_jkm_employer: 4_500,
        bpjs_employee_total: 0,
        bpjs_employer_total: 8_100
      })

    nol_slip =
      slip.(nol, %{
        bpjs_wage_base: 4_000_000,
        warnings: [
          "BPJS tidak dihitung: toggle BPJS karyawan kontrak mati (OI-08 belum diputuskan)"
        ]
      })

    approval_totals =
      Keyword.get(opts, :approval_totals, %{
        "bpjs_employee" => 190_000,
        "bpjs_employer" => 494_500
      })

    {:ok, run} =
      run
      |> Run.changeset(%{status: status, approval_totals: approval_totals})
      |> Repo.update()

    %{
      run: run,
      tetap: tetap,
      harian: harian,
      nol: nol,
      slips: [tetap_slip, harian_slip, nol_slip]
    }
  end

  describe "UAT-43: rekap dari run terbit dibaca dari rincian slip" do
    test "total per program/lembaga = total slip, peserta, beban perusahaan, catatan nol/Harian" do
      %{run: run, tetap: tetap, harian: harian, nol: nol} = run_with_slips!()
      recap = Bpjs.recap(run)

      assert recap.published?
      refute recap.preview?
      assert recap.can_mark_paid?
      refute recap.has_discrepancy?
      assert recap.approval.discrepancy? == false

      # Kesehatan: hanya tetap; Ketenagakerjaan: tetap + Harian.
      assert recap.summary["kesehatan"] == %{
               participants: 1,
               employee_total: 47_500,
               employer_total: 190_000,
               total: 237_500
             }

      assert recap.summary["ketenagakerjaan"] == %{
               participants: 2,
               employee_total: 142_500,
               employer_total: 304_500,
               total: 447_000
             }

      assert recap.totals.employee_total == 190_000
      assert recap.totals.employer_total == 494_500
      assert recap.totals.total == 684_500
      assert recap.totals.slip_employee_total == 190_000
      assert recap.totals.slip_employer_total == 494_500

      rows = Map.new(recap.rows, &{&1.employee.id, &1})
      assert rows[tetap.id].programs.jht == %{employee: 95_000, employer: 175_750, total: 270_750}
      assert rows[tetap.id].programs.jkk == %{employee: 0, employer: 11_400, total: 11_400}
      assert rows[harian.id].note =~ "JKK + JKM"
      assert rows[nol.id].total == 0
      assert rows[nol.id].note =~ "toggle BPJS karyawan kontrak mati"
    end

    test "integrasi generate + terbit maker-checker: rekap sama dengan slip terbit" do
      hr = hr_user()
      employee = employee_fixture(%{name: "Integrasi BPJS"})
      salary_config_fixture(employee)
      {:ok, run} = Payroll.create_run(2026, 11, hr)
      assert {:ok, %{generated: 1}} = Payroll.generate_payslips(run, hr)
      assert {:ok, published} = publish_via_approval!(run, hr)

      recap = Bpjs.recap(published)
      slip = hd(recap.rows).payslip
      assert recap.totals.employee_total == slip.bpjs_employee_total
      assert recap.totals.employer_total == slip.bpjs_employer_total
      assert recap.summary["kesehatan"].total == 237_500
      assert recap.summary["ketenagakerjaan"].total == 447_000 - 8_100
      refute recap.has_discrepancy?
    end

    test "pratinjau run belum terbit berlabel dan tidak bisa ditandai terbayar" do
      hr = hr_user()
      %{run: run} = run_with_slips!("draft")
      recap = Bpjs.recap(run)
      assert recap.preview?
      refute recap.can_mark_paid?

      assert {:error, :not_published} =
               Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-11-26"}, hr)
    end
  end

  describe "selisih rincian vs total slip/snapshot persetujuan" do
    test "koreksi total tanpa rincian terdeteksi per karyawan dan memblokir terbayar" do
      hr = hr_user()
      %{run: run, slips: [tetap_slip | _]} = run_with_slips!()

      # Koreksi bpjs_employee_total manual (Sprint 22) tanpa
      # mengubah rincian per program.
      Repo.update_all(from(p in Payslip, where: p.id == ^tetap_slip.id),
        set: [bpjs_employee_total: 185_000]
      )

      recap = Bpjs.recap(run)
      assert recap.has_discrepancy?
      refute recap.can_mark_paid?
      assert [%{diff_employee: -5_000, diff_employer: 0}] = recap.discrepancies

      assert {:error, :discrepancy} =
               Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-11-26"}, hr)
    end

    test "snapshot persetujuan berbeda dari rincian memblokir; run lama tanpa snapshot tidak" do
      hr = hr_user()

      %{run: run} =
        run_with_slips!("published",
          approval_totals: %{"bpjs_employee" => 190_000, "bpjs_employer" => 490_000}
        )

      recap = Bpjs.recap(run)
      assert recap.approval.diff_employer == -4_500
      assert recap.has_discrepancy?

      assert {:error, :discrepancy} =
               Bpjs.mark_paid(run, "ketenagakerjaan", %{"paid_on" => "2026-11-26"}, hr)

      %{run: old_run} = run_with_slips!("published", month: 10, approval_totals: nil)
      old_recap = Bpjs.recap(old_run)
      assert old_recap.approval == nil
      refute old_recap.has_discrepancy?
      assert old_recap.can_mark_paid?
    end
  end

  describe "status terbayar manual per lembaga" do
    test "tandai Kesehatan terbayar + bukti, Ketenagakerjaan belum di panel + umur" do
      hr = hr_user()
      %{run: run} = run_with_slips!()

      assert {:ok, recap} =
               Bpjs.mark_paid(
                 run,
                 "kesehatan",
                 %{"paid_on" => "2026-11-26", "note" => "VA-12345"},
                 hr,
                 pdf_file("bukti-kesehatan.pdf"),
                 today: ~D[2026-11-26]
               )

      assert recap.status == "terbayar"
      assert recap.paid_on == ~D[2026-11-26]
      assert recap.paid_by_id == hr.id
      assert recap.note == "VA-12345"
      refute recap.recorded_late
      assert recap.proof_filename == "bukti-kesehatan.pdf"
      assert recap.totals_snapshot["total"] == 237_500
      assert recap.totals_snapshot["recap_employer_total"] == 494_500

      assert {:error, :already_paid} =
               Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-11-27"}, hr)

      panel = Bpjs.dashboard_panel(~D[2026-12-02])
      assert panel.count == 1
      assert panel.ketenagakerjaan_count == 1
      assert panel.kesehatan_count == 0
      assert [%{institution: "ketenagakerjaan", age_days: 7, total: 447_000}] = panel.entries

      history = Bpjs.list_history(recap)
      assert [%{action: "terbayar", actor_id: actor_id}] = history
      assert actor_id == hr.id
    end

    test "izin: payroll.view saja tidak bisa menandai, payroll.manage bisa; tanpa permission baru" do
      assert length(Authorization.permission_keys()) == 43
      viewer = user_with_permissions_fixture(["payroll.view"])
      manager = user_with_permissions_fixture(["payroll.manage"])
      %{run: run} = run_with_slips!()

      assert Bpjs.can_view?(viewer)
      assert Bpjs.can_view?(manager)
      refute Bpjs.can_manage?(viewer)

      assert {:error, :unauthorized} =
               Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-11-26"}, viewer)

      assert {:ok, _recap} =
               Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-11-26"}, manager)
    end

    test "tanggal bayar wajib dan tidak masa depan; retroaktif berlabel susulan" do
      hr = hr_user()
      %{run: run} = run_with_slips!()

      assert {:error, :paid_on_required} = Bpjs.mark_paid(run, "kesehatan", %{}, hr)

      assert {:error, :paid_on_in_future} =
               Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-12-31"}, hr, nil,
                 today: ~D[2026-12-28]
               )

      # Periode lama ditandai retroaktif tanggal sebenarnya.
      assert {:ok, recap} =
               Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-11-30"}, hr, nil,
                 today: ~D[2026-12-28]
               )

      assert recap.recorded_late

      # Label susulan eksplisit walau tanggal bayar hari ini.
      assert {:ok, tk} =
               Bpjs.mark_paid(
                 run,
                 "ketenagakerjaan",
                 %{"paid_on" => "2026-12-28", "recorded_late" => "true"},
                 hr,
                 nil,
                 today: ~D[2026-12-28]
               )

      assert tk.recorded_late
    end

    test "batal beralasan + riwayat, bukti dibersihkan; batal tanpa alasan ditolak" do
      hr = hr_user()
      %{run: run} = run_with_slips!()

      {:ok, recap} =
        Bpjs.mark_paid(
          run,
          "kesehatan",
          %{"paid_on" => "2026-11-26", "note" => "VA-1"},
          hr,
          pdf_file()
        )

      proof_key = recap.proof_storage_key
      assert {:ok, _binary, _type} = Hris.Attendance.Storage.fetch(proof_key)

      assert {:error, :reason_required} = Bpjs.cancel_paid(recap, "  ", hr)

      assert {:ok, cancelled} = Bpjs.cancel_paid(recap, "salah lembaga", hr)
      assert cancelled.status == "belum_dibayar"
      assert cancelled.paid_on == nil
      assert cancelled.proof_storage_key == nil
      assert {:error, _} = Hris.Attendance.Storage.fetch(proof_key)

      history = Bpjs.list_history(cancelled)
      assert Enum.map(history, & &1.action) == ["terbayar", "batal_terbayar"]
      assert List.last(history).reason == "salah lembaga"
      assert List.last(history).detail["note"] == "VA-1"

      # Bisa ditandai lagi sesudah dibatalkan.
      assert {:ok, _again} =
               Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-11-27"}, hr)
    end

    test "unggah bukti sesudah terbayar + audit akses bukti" do
      hr = hr_user()
      %{run: run} = run_with_slips!()
      {:ok, recap} = Bpjs.mark_paid(run, "ketenagakerjaan", %{"paid_on" => "2026-11-26"}, hr)
      assert recap.proof_storage_key == nil
      refute Bpjs.can_view_proof?(hr, recap)

      assert {:ok, with_proof} = Bpjs.attach_proof(recap, hr, pdf_file("bukti-tk.pdf"))
      assert with_proof.proof_filename == "bukti-tk.pdf"
      assert Bpjs.can_view_proof?(hr, with_proof)
      refute Bpjs.can_view_proof?(user_with_role_fixture("karyawan"), with_proof)

      assert {:ok, _} = Bpjs.record_proof_access(hr, with_proof, "bukti_diunduh")

      actions = with_proof |> Bpjs.list_history() |> Enum.map(& &1.action)
      assert actions == ["terbayar", "bukti_diunggah", "bukti_diunduh"]
      assert Repo.aggregate(RecapHistory, :count) == 3
      assert Repo.aggregate(Recap, :count) == 1
    end
  end

  describe "pengingat H+3/H+7 payday" do
    test "ke payroll.manage, dedupe, hanya belum terbayar, tanpa nominal/tenggat hukum" do
      hr = hr_user()
      %{run: run} = run_with_slips!()
      # Gajian 25 Nov 2026: H+3 = 28 Nov, H+7 = 2 Des.
      {:ok, _} = Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-11-26"}, hr)

      result = Bpjs.send_reminders(~D[2026-11-28])
      assert result.created == 1

      # Idempoten: jalan lagi hari yang sama tidak menggandakan.
      assert Bpjs.send_reminders(~D[2026-11-28]).created == 0
      assert Bpjs.send_reminders(~D[2026-12-02]).created == 1
      # Bukan H+3/H+7: tidak ada pengingat.
      assert Bpjs.send_reminders(~D[2026-11-30]).created == 0

      notifications =
        Repo.all(
          from n in Notification,
            where: n.event_type == "bpjs_recap_reminder",
            order_by: [asc: n.id]
        )

      assert length(notifications) == 2
      assert Enum.all?(notifications, &(&1.category == "payroll"))
      assert Enum.all?(notifications, &(&1.recipient_user_id == hr.id))
      assert Enum.all?(notifications, &(&1.body =~ "Ketenagakerjaan"))
      assert Enum.all?(notifications, &(&1.body =~ "bukan tenggat hukum"))
      refute Enum.any?(notifications, &(&1.body =~ "447"))
      refute Enum.any?(notifications, &(&1.email_body =~ "447"))
      _ = Notifications
    end
  end

  describe "laporan bpjs (FR-09)" do
    test "CSV dua dataset, XLSX dua lembar, PDF ringkasan, audit, tanpa nomor kepesertaan" do
      hr = hr_user()
      %{run: run} = run_with_slips!()
      {:ok, _} = Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-11-26"}, hr)

      assert Reports.permission_for("bpjs") == "reports.export_payroll"
      assert "bpjs" in Reports.report_keys()

      assert {:ok, ringkasan} =
               Reports.build_file(
                 "bpjs",
                 %{"format" => "csv", "dataset" => "ringkasan", "run_id" => "#{run.id}"},
                 hr
               )

      assert ringkasan.binary =~ "BPJS Kesehatan"
      assert ringkasan.binary =~ "237500"
      assert ringkasan.binary =~ "Terbayar"
      refute ringkasan.binary =~ "kepesertaan"

      assert {:ok, karyawan} =
               Reports.build_file(
                 "bpjs",
                 %{"format" => "csv", "dataset" => "karyawan", "run_id" => "#{run.id}"},
                 hr
               )

      assert karyawan.binary =~ "Tetap BPJS"
      assert karyawan.binary =~ "47500"
      assert karyawan.binary =~ "Harian: JKK + JKM"
      refute karyawan.binary =~ "Nomor Kepesertaan"

      assert {:error, message} =
               Reports.build_file("bpjs", %{"format" => "csv", "run_id" => "#{run.id}"}, hr)

      assert message =~ "dataset"

      assert {:ok, xlsx} =
               Reports.build_file("bpjs", %{"format" => "xlsx", "run_id" => "#{run.id}"}, hr)

      assert Enum.map(xlsx.datasets, & &1.sheet_name) == ["Ringkasan Lembaga", "Per Karyawan"]
      {:ok, files} = :zip.unzip(xlsx.binary, [:memory])
      names = Enum.map(files, fn {name, _} -> to_string(name) end)
      assert Enum.any?(names, &(&1 =~ "worksheets/sheet1.xml"))
      assert Enum.any?(names, &(&1 =~ "worksheets/sheet2.xml"))

      assert {:ok, pdf} =
               Reports.build_file("bpjs", %{"format" => "pdf", "run_id" => "#{run.id}"}, hr)

      assert Enum.map(pdf.datasets, & &1.key) == ["bpjs_ringkasan"]
      assert binary_part(pdf.binary, 0, 4) == "%PDF"
      assert pdf.filters["run_id"] == run.id

      logs = Reports.log_export!(hr, xlsx)
      assert Enum.map(logs, & &1.report) == ["bpjs_ringkasan", "bpjs"]
      assert Repo.aggregate(ExportLog, :count) == 2
    end

    test "ekspor pratinjau belum terbit berlabel jelas" do
      hr = hr_user()
      %{run: run} = run_with_slips!("draft")

      assert {:ok, file} =
               Reports.build_file(
                 "bpjs",
                 %{"format" => "csv", "dataset" => "ringkasan", "run_id" => "#{run.id}"},
                 hr
               )

      assert file.file_name =~ "draf"
    end
  end

  describe "migrasi FR-23 rollback + up di atas data lama" do
    test "run terbit + slip lama utuh, tabel rekap hilang lalu kembali, permission tetap 43" do
      hr = hr_user()
      %{run: run, slips: [slip | _]} = run_with_slips!()
      {:ok, _recap} = Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-11-26"}, hr)

      migration = Hris.Repo.Migrations.Sprint23Fr23RekapBpjs

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261228170000_sprint23_fr23_rekap_bpjs.exs",
          File.cwd!()
        )
      end

      run_migration = fn operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_228_170_000,
          migration,
          :forward,
          operation,
          operation,
          log: false
        )
      end

      run_migration.(:down)

      assert Repo.one!(from r in "payroll_runs", where: r.id == ^run.id, select: r.status) ==
               "published"

      assert [{190_000, 486_400}] ==
               Repo.all(
                 from p in "payslips",
                   where: p.id == ^slip.id,
                   select: {p.bpjs_employee_total, p.bpjs_employer_total}
               )

      assert_raise Postgrex.Error, fn -> Repo.aggregate(Recap, :count) end

      run_migration.(:up)

      assert Repo.aggregate(Recap, :count) == 0
      assert length(Authorization.permission_keys()) == 43

      # Rekap periode lama bisa ditandai retroaktif sesudah up.
      assert {:ok, recap} =
               Bpjs.mark_paid(run, "kesehatan", %{"paid_on" => "2026-11-26"}, hr, nil,
                 today: ~D[2026-12-28]
               )

      assert recap.recorded_late

      run_migration.(:down)
      run_migration.(:up)
      assert Repo.aggregate(Recap, :count) == 0
    end
  end
end
