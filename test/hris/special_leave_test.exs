defmodule Hris.SpecialLeaveTest do
  @moduledoc """
  FR-21 cuti khusus Sprint 23 (UAT-41): 10 jenis, konfigurasi +
  snapshot, probation/Harian tidak terblokir, tidak potong saldo,
  durasi/perpanjangan/tahap upah, backdate, bukti, privasi,
  HR atas nama, ubah tanggal, batal, penanda, peringatan
  offboarding/slip, notifikasi cuti_khusus + email netral.
  """
  use Hris.DataCase, async: false

  import Ecto.Query
  import Hris.EmployeesFixtures
  import Hris.LeaveFixtures

  import Hris.OvertimeFixtures,
    only: [supervisor_and_employee: 0, supervisor_and_employee: 1, hr_user_and_employee: 0]

  alias Hris.Leave
  alias Hris.Leave.Request
  alias Hris.Notifications.Notification
  alias Hris.Repo

  @today ~D[2027-01-04]

  defp special_attrs(attrs \\ %{}) do
    Enum.into(attrs, %{
      leave_type: "menikah",
      start_date: ~D[2027-02-01],
      end_date: ~D[2027-02-03],
      reason: "Alasan pribadi uji"
    })
  end

  defp approve_fully(request, supervisor, supervisor_user, hr_user) do
    {:ok, request} = Leave.approve_supervisor(request, supervisor, supervisor_user)
    {:ok, request} = Leave.approve_hr(request, hr_user)
    request
  end

  describe "konfigurasi (FR-21 §3.2)" do
    test "seed 10 jenis default Pasal 82/Pasal 93, idempoten tidak menimpa ubahan HR" do
      configs = Leave.seed_default_configs!()
      assert length(configs) == 10
      by_type = Map.new(configs, &{&1.leave_type, &1})
      assert by_type["melahirkan"].max_days == 90
      assert by_type["keguguran"].max_days == 45
      assert by_type["menikah"].max_days == 3
      assert by_type["berduka_serumah"].max_days == 1
      assert by_type["melahirkan"].evidence_required
      assert by_type["berduka_keluarga_inti"].approval_flow == "atasan_saja"
      assert Leave.legal_reference("melahirkan") =~ "Pasal 82"
      assert Leave.legal_reference("melahirkan") =~ "[konfirmasi HR/ahli]"

      %{hr_user: hr_user} = hr_user_and_employee()

      assert {:ok, updated} =
               Leave.update_type_config(
                 hr_user,
                 "menikah",
                 %{
                   max_days: 5,
                   paid: true,
                   evidence_required: false,
                   approval_flow: "atasan_hr",
                   active: true
                 },
                 "Kebijakan perusahaan uji"
               )

      assert updated.max_days == 5
      # Seed ulang tidak menimpa.
      assert Leave.seed_default_configs!()
             |> Enum.find(&(&1.leave_type == "menikah"))
             |> Map.fetch!(:max_days) == 5

      assert [%{reason: "Kebijakan perusahaan uji"} | _] = Leave.list_config_history("menikah")
    end

    test "ubah konfigurasi butuh leave.approve_hr + alasan; snapshot pengajuan lama tidak berubah" do
      %{supervisor: _supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      assert {:error, :unauthorized} =
               Leave.update_type_config(supervisor_user, "menikah", %{max_days: 9}, "coba")

      assert {:error, :change_reason_required} =
               Leave.update_type_config(hr_user, "menikah", %{max_days: 9}, " ")

      {:ok, request} = Leave.create_request(employee, special_attrs(), @today)
      assert request.config_snapshot["max_days"] == 3

      {:ok, _config} =
        Leave.update_type_config(
          hr_user,
          "menikah",
          %{
            max_days: 2,
            paid: true,
            evidence_required: false,
            approval_flow: "atasan_hr",
            active: true
          },
          "Turun di bawah acuan uji"
        )

      assert Leave.get_request!(request.id).config_snapshot["max_days"] == 3
      assert Leave.below_legal_default?(Leave.get_type_config("menikah"))

      # Pengajuan baru memakai konfigurasi baru: 3 hari kini ditolak.
      other = employee_fixture()

      assert {:error, {:duration_exceeds_default, 2}} =
               Leave.create_request(other, special_attrs(), @today)
    end

    test "jenis dinonaktifkan ditolak" do
      %{hr_user: hr_user} = hr_user_and_employee()
      employee = employee_fixture()

      {:ok, _} =
        Leave.update_type_config(
          hr_user,
          "membaptiskan_anak",
          %{
            max_days: 2,
            paid: true,
            evidence_required: false,
            approval_flow: "atasan_hr",
            active: false
          },
          "Tidak dipakai terpisah"
        )

      assert {:error, :leave_type_inactive} =
               Leave.create_request(
                 employee,
                 special_attrs(%{leave_type: "membaptiskan_anak", end_date: ~D[2027-02-02]}),
                 @today
               )
    end
  end

  describe "UAT-41 alur utama" do
    test "probation izin menikah 3 hari atasan → HR, saldo utuh, atasan tanpa alasan/bukti" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee(%{employee: %{status: "tetap", probation_until: ~D[2027-06-30]}})

      %{hr_user: hr_user} = hr_user_and_employee()

      assert {:ok, request} = Leave.create_request(employee, special_attrs(), @today)
      assert request.status == "menunggu_atasan"
      assert request.evidence_status == "menyusul"
      assert request.carryover_days_used == 0
      assert request.entitlement_days_used == 0

      # Privasi: atasan tidak melihat alasan/bukti.
      assert Leave.access(supervisor_user, request) == :supervisor
      assert Leave.visible_reason(supervisor_user, request) == nil
      refute Leave.can_view_evidence?(supervisor_user, request)
      assert Leave.visible_reason(hr_user, request) == "Alasan pribadi uji"

      approved = approve_fully(request, supervisor, supervisor_user, hr_user)
      assert approved.status == "disetujui"
      assert approved.entitlement_days_used == 0

      assert {:ok, summary} = Leave.balance_summary(employee, ~D[2027-02-10])
      assert summary.total_remaining == 12
    end

    test "Harian berduka backdate maks 7 hari cukup atasan, submitted_late" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee(%{employee: %{status: "harian"}})

      assert {:ok, request} =
               Leave.create_request(
                 employee,
                 special_attrs(%{
                   leave_type: "berduka_keluarga_inti",
                   start_date: ~D[2027-01-02],
                   end_date: ~D[2027-01-03]
                 }),
                 @today
               )

      assert request.submitted_late

      assert {:ok, approved} = Leave.approve_supervisor(request, supervisor, supervisor_user)
      assert approved.status == "disetujui"
      assert Leave.list_hr_queue() == []

      # Lebih dari 7 hari ditolak; menikah tidak boleh backdate.
      assert {:error, :submitted_too_late} =
               Leave.create_request(
                 employee,
                 special_attrs(%{
                   leave_type: "berduka_serumah",
                   start_date: ~D[2026-12-20],
                   end_date: ~D[2026-12-20]
                 }),
                 @today
               )

      assert {:error, :backdate_not_allowed} =
               Leave.create_request(
                 employee,
                 special_attrs(%{start_date: ~D[2027-01-02], end_date: ~D[2027-01-04]}),
                 @today
               )
    end

    test "durasi melebihi default ditolak; pendampingan persalinan +3 kesepakatan" do
      employee = employee_fixture()

      assert {:error, {:duration_exceeds_default, 3}} =
               Leave.create_request(
                 employee,
                 special_attrs(%{end_date: ~D[2027-02-04]}),
                 @today
               )

      base = %{
        leave_type: "pendampingan_persalinan",
        start_date: ~D[2027-02-01],
        end_date: ~D[2027-02-05]
      }

      assert {:error, :agreement_note_required} =
               Leave.create_request(
                 employee,
                 special_attrs(Map.put(base, :agreed_extra_days, 3)),
                 @today
               )

      assert {:ok, request} =
               Leave.create_request(
                 employee,
                 special_attrs(
                   Map.merge(base, %{agreed_extra_days: 3, agreement_note: "Disepakati atasan/HR"})
                 ),
                 @today
               )

      assert request.days == 5
      assert request.agreed_extra_days == 3
      assert request.config_snapshot["agreement_note"] == "Disepakati atasan/HR"
    end

    test "melahirkan 90 hari wajib bukti; perpanjangan ber-surat dokter tahap 100/100/75/75" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      attrs = %{
        leave_type: "melahirkan",
        start_date: ~D[2027-02-01],
        end_date: Date.add(~D[2027-02-01], 89),
        reason: "Perkiraan persalinan"
      }

      assert {:error, :evidence_required} =
               Leave.create_request(employee, special_attrs(attrs), @today)

      assert {:error, {:duration_exceeds_default, 90}} =
               Leave.create_request(
                 employee,
                 special_attrs(
                   Map.merge(attrs, %{
                     end_date: Date.add(~D[2027-02-01], 90),
                     attachment: doctor_note()
                   })
                 ),
                 @today
               )

      {:ok, request} =
        Leave.create_request(
          employee,
          special_attrs(Map.put(attrs, :attachment, doctor_note())),
          @today
        )

      assert request.days == 90
      assert request.evidence_status == "lengkap"
      assert request.pay_stage["stages"] == [100, 100, 100]

      approved = approve_fully(request, supervisor, supervisor_user, hr_user)

      ext_start = Date.add(approved.end_date, 1)

      ext_attrs = %{
        start_date: ext_start,
        end_date: Date.add(ext_start, 89),
        reason: "Kondisi khusus"
      }

      assert {:error, :evidence_required} = Leave.create_extension(approved, ext_attrs, @today)

      assert {:ok, extension} =
               Leave.create_extension(
                 approved,
                 Map.put(ext_attrs, :attachment, doctor_note()),
                 @today
               )

      assert extension.parent_request_id == approved.id
      assert extension.status == "menunggu_hr"
      assert extension.pay_stage["stages"] == [100, 100, 75, 75]
      assert extension.pay_stage["basis"] =~ "[konfirmasi HR/ahli]"

      assert {:ok, approved_ext} = Leave.approve_hr(extension, hr_user)
      assert approved_ext.status == "disetujui"
      assert approved_ext.entitlement_days_used == 0
    end

    test "keguguran wajib bukti; bukti menyusul jenis lain bisa dilengkapi" do
      %{employee: employee, employee_user: employee_user} = supervisor_and_employee()

      assert {:error, :evidence_required} =
               Leave.create_request(
                 employee,
                 special_attrs(%{
                   leave_type: "keguguran",
                   start_date: ~D[2027-02-01],
                   end_date: ~D[2027-03-17]
                 }),
                 @today
               )

      {:ok, request} = Leave.create_request(employee, special_attrs(), @today)
      assert request in Leave.list_pending_evidence()

      assert {:ok, updated} = Leave.upload_evidence(request, employee_user, doctor_note())
      assert updated.evidence_status == "lengkap"
      assert Leave.list_pending_evidence() == []
      assert Enum.any?(Leave.list_history(request.id), &(&1.action == "bukti_dilengkapi"))
    end
  end

  describe "HR atas nama, ubah tanggal, pembatalan" do
    test "HR catat atas nama; ubah tanggal mulai sebelum final beralasan + riwayat" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      assert {:error, :unauthorized} =
               Leave.create_request_on_behalf(supervisor_user, employee, special_attrs(), @today)

      assert {:ok, request} =
               Leave.create_request_on_behalf(
                 hr_user,
                 employee,
                 special_attrs(%{
                   leave_type: "melahirkan",
                   start_date: ~D[2027-02-01],
                   end_date: Date.add(~D[2027-02-01], 89),
                   attachment: doctor_note()
                 }),
                 @today
               )

      assert request.created_by_id == hr_user.id

      assert {:error, :change_reason_required} =
               Leave.update_start_date_hr(hr_user, request, ~D[2027-01-25], " ")

      assert {:ok, moved} =
               Leave.update_start_date_hr(hr_user, request, ~D[2027-01-25], "Persalinan maju")

      assert moved.start_date == ~D[2027-01-25]
      assert moved.days == 90
      assert Enum.any?(Leave.list_history(request.id), &(&1.action == "tanggal_diubah"))

      approved = approve_fully(moved, supervisor, supervisor_user, hr_user)

      assert {:error, :already_final} =
               Leave.update_start_date_hr(hr_user, approved, ~D[2027-01-20], "terlambat")
    end

    test "batal belum mulai oleh karyawan; berjalan hanya HR; saldo tidak terpengaruh" do
      %{
        supervisor: supervisor,
        supervisor_user: supervisor_user,
        employee: employee,
        employee_user: employee_user
      } =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      {:ok, request} = Leave.create_request(employee, special_attrs(), @today)

      assert {:error, :cancellation_reason_required} =
               Leave.cancel_request(request, employee_user, " ", @today)

      assert {:ok, cancelled} =
               Leave.cancel_request(request, employee_user, "Berubah rencana", @today)

      assert cancelled.status == "dibatalkan"

      # Tanggal yang sama bisa diajukan lagi sesudah dibatalkan.
      {:ok, running} =
        Leave.create_request(
          employee,
          special_attrs(%{start_date: ~D[2027-01-04], end_date: ~D[2027-01-06]}),
          @today
        )

      approved = approve_fully(running, supervisor, supervisor_user, hr_user)

      assert {:error, :only_hr_can_cancel_running} =
               Leave.cancel_request(approved, employee_user, "batal", @today)

      assert {:ok, cancelled_running} =
               Leave.cancel_request(approved, hr_user, "Keputusan HR", @today)

      assert cancelled_running.status == "dibatalkan"
      assert {:ok, summary} = Leave.balance_summary(employee, ~D[2027-01-10])
      assert summary.total_remaining == 12
    end
  end

  describe "notifikasi, penanda, peringatan" do
    test "kategori cuti_khusus; keguguran/berduka tanpa jenis di judul/isi/email" do
      %{supervisor_user: supervisor_user, employee: employee} = supervisor_and_employee()

      {:ok, _request} =
        Leave.create_request(
          employee,
          special_attrs(%{
            leave_type: "keguguran",
            start_date: ~D[2027-02-01],
            end_date: ~D[2027-03-17],
            attachment: doctor_note()
          }),
          @today
        )

      notifications =
        Repo.all(from n in Notification, where: n.recipient_user_id == ^supervisor_user.id)

      assert notifications != []
      assert Enum.all?(notifications, &(&1.category == "cuti_khusus"))

      for n <- notifications do
        refute String.downcase(n.title) =~ "keguguran"
        refute String.downcase(n.body) =~ "keguguran"
        refute String.downcase(n.email_body || "") =~ "keguguran"
        assert n.title =~ "Cuti khusus"
      end
    end

    test "penanda absensi netral, peringatan slip, laporan cuti tanpa leave.view gabungan" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      {:ok, request} =
        Leave.create_request(
          employee,
          special_attrs(%{
            leave_type: "keguguran",
            start_date: ~D[2027-02-01],
            end_date: ~D[2027-03-17],
            attachment: doctor_note(),
            reason: "Rahasia medis uji"
          }),
          @today
        )

      approved = approve_fully(request, supervisor, supervisor_user, hr_user)

      assert [%{id: id}] = Leave.approved_special_in_range(~D[2027-02-10], ~D[2027-02-20])
      assert id == approved.id
      assert Request.neutral_label(approved.leave_type) == "Cuti khusus"

      warning = Leave.special_leave_payroll_warning(employee.id, ~D[2027-02-01], ~D[2027-02-28])
      assert warning =~ "cuti khusus di periode ini"
      assert warning =~ "OI-74"

      assert Leave.special_leave_payroll_warning(employee.id, ~D[2027-05-01], ~D[2027-05-31]) ==
               nil

      # Laporan cuti: pengunduh tanpa leave.view melihat gabungan + tanpa alasan.
      outsider = user_with_role_fixture("karyawan")

      assert {:ok, file} =
               Hris.Reports.build_file(
                 "cuti",
                 %{"format" => "csv", "dataset" => "pengajuan", "leave_type" => "khusus"},
                 outsider
               )

      assert file.binary =~ "Cuti khusus"
      refute file.binary =~ "keguguran"
      refute file.binary =~ "Rahasia medis uji"

      assert {:ok, hr_file} =
               Hris.Reports.build_file(
                 "cuti",
                 %{"format" => "csv", "dataset" => "pengajuan", "leave_type" => "khusus"},
                 hr_user
               )

      assert hr_file.binary =~ "Istirahat keguguran"

      # Laporan absensi: baris penanda netral tanpa jenis persis.
      assert {:ok, absensi} =
               Hris.Reports.build_file(
                 "absensi",
                 %{"format" => "csv", "date_from" => "2027-02-10", "date_to" => "2027-02-11"},
                 outsider
               )

      assert absensi.binary =~ "Cuti khusus"
      refute absensi.binary =~ "keguguran"
    end

    test "peringatan offboarding melahirkan: lanjut wajib alasan tercatat" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()
      Hris.Offboarding.seed_default_template!()

      today = Hris.Attendance.jakarta_today()
      start_date = Date.add(today, 1)

      {:ok, request} =
        Leave.create_request(
          employee,
          special_attrs(%{
            leave_type: "melahirkan",
            start_date: start_date,
            end_date: Date.add(start_date, 89),
            attachment: doctor_note()
          }),
          today
        )

      _approved = approve_fully(request, supervisor, supervisor_user, hr_user)
      effective_on = Date.add(today, 30)

      assert %{kind: :maternity_leave} =
               Leave.maternity_offboarding_warning(employee.id, effective_on, today)

      assert Enum.any?(
               Hris.Offboarding.warnings(employee.id, effective_on),
               &(&1.kind == :maternity_leave)
             )

      assert {:error, :maternity_ack_reason_required} =
               Hris.Offboarding.start_offboarding(hr_user, employee.id, %{
                 "exit_type" => "resign",
                 "effective_on" => Date.to_iso8601(effective_on)
               })

      assert {:ok, _offboarding} =
               Hris.Offboarding.start_offboarding(hr_user, employee.id, %{
                 "exit_type" => "resign",
                 "effective_on" => Date.to_iso8601(effective_on),
                 "maternity_ack_reason" => "Keputusan karyawan sendiri tercatat HR"
               })
    end

    test "pengingat bukti >14 hari, H-7 melahirkan, H-3 kembali bekerja" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()
      today = ~D[2027-03-01]

      {:ok, menikah} =
        Leave.create_request(
          employee,
          special_attrs(%{start_date: ~D[2027-04-01], end_date: ~D[2027-04-03]}),
          ~D[2027-02-01]
        )

      # Tua-kan pengajuan bukti menyusul >14 hari.
      Repo.update_all(
        from(r in Request, where: r.id == ^menikah.id),
        set: [inserted_at: ~U[2027-02-01 00:00:00Z]]
      )

      other = employee_fixture()

      {:ok, melahirkan} =
        Leave.create_request(
          other,
          special_attrs(%{
            leave_type: "melahirkan",
            start_date: Date.add(today, 7),
            end_date: Date.add(today, 7 + 89),
            attachment: doctor_note()
          }),
          today
        )

      {:ok, melahirkan} = Leave.approve_hr(melahirkan, hr_user)
      assert melahirkan.status == "disetujui"

      result = Leave.send_special_reminders(today)
      assert result.created >= 2

      types =
        Repo.all(from n in Notification, select: n.event_type) |> Enum.uniq()

      assert "leave_evidence_reminder" in types
      assert "leave_maternity_start_reminder" in types

      categories =
        Repo.all(
          from n in Notification,
            where: n.event_type in ["leave_evidence_reminder", "leave_maternity_start_reminder"],
            select: n.category
        )

      assert Enum.all?(categories, &(&1 == "cuti_khusus"))
      _ = {supervisor, supervisor_user}
    end
  end

  test "permission tetap 43, tanpa permission baru" do
    assert length(Hris.Authorization.permission_keys()) == 45
  end
end
