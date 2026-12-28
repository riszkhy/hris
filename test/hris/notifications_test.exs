defmodule Hris.NotificationsTest do
  @moduledoc """
  Sprint 12 FR-10: konteks notifikasi, penerima persis per peristiwa
  (L1-L6/C1-C9/K1-K3/P1), dedupe, preferensi, transaksi.
  Pemetaan UAT-15/16/17 (spesifikasi §11).
  """
  use Hris.DataCase, async: false

  import Hris.EmployeesFixtures
  import Hris.LeaveFixtures
  import Hris.OvertimeFixtures
  import Hris.PayrollFixtures

  alias Hris.Accounts.{Role, RolePermission}
  alias Hris.Attendance
  alias Hris.Authorization
  alias Hris.Leave
  alias Hris.Notifications
  alias Hris.Notifications.{Delivery, Events, Notification}
  alias Hris.Overtime
  alias Hris.Payroll

  setup do
    previous = Application.get_env(:hris, :overtime)
    Application.put_env(:hris, :overtime, monthly_cap_minutes: nil)
    on_exit(fn -> Application.put_env(:hris, :overtime, previous) end)
    :ok
  end

  defp notifications_for(user_id) do
    Repo.all(
      from n in Notification,
        where: n.recipient_user_id == ^user_id,
        order_by: [asc: n.id]
    )
  end

  defp event_types_for(user_id), do: Enum.map(notifications_for(user_id), & &1.event_type)

  defp deliveries_for(user_id) do
    Repo.all(from d in Delivery, where: d.recipient_user_id == ^user_id, order_by: [asc: d.id])
  end

  defp attrs(overrides \\ %{}) do
    Map.merge(
      %{
        event_type: "queue_reminder",
        category: "approval",
        title: "Judul uji",
        body: "Isi uji",
        path: "/notifikasi",
        entity_type: "overtime_request",
        entity_id: 1,
        dedupe_key: "queue_reminder:overtime_request:1:1"
      },
      overrides
    )
  end

  describe "notify/2 dedupe, penerima aktif, delivery + job" do
    test "satu baris, satu delivery menunggu, satu job; panggil ulang tidak menggandakan" do
      user = user_with_role_fixture("karyawan")

      assert {:ok, %{created: 1, skipped_duplicate: 0}} = Notifications.notify([user.id], attrs())
      assert {:ok, %{created: 0, skipped_duplicate: 1}} = Notifications.notify([user.id], attrs())

      assert [%Notification{}] = notifications_for(user.id)
      assert [%Delivery{status: "menunggu", channel: "email"}] = deliveries_for(user.id)

      jobs =
        Repo.all(
          from j in Oban.Job, where: j.worker == "Hris.Notifications.Workers.EmailDelivery"
        )

      assert length(jobs) == 1
      assert hd(jobs).queue == "notifications"
    end

    test "penerima nonaktif/tidak ada dilewati terhitung, penerima kosong bukan error" do
      user = user_with_role_fixture("karyawan")
      {:ok, _} = user |> Ecto.Changeset.change(%{status: "nonaktif"}) |> Repo.update()

      assert {:ok, %{created: 0, skipped_inactive: 2}} =
               Notifications.notify([user.id, 999_999], attrs())

      assert {:ok, %{created: 0}} = Notifications.notify([], attrs())
      assert notifications_for(user.id) == []
    end

    test "broadcast PubSub ke topik penerima sesudah commit" do
      user = user_with_role_fixture("karyawan")
      Phoenix.PubSub.subscribe(Hris.PubSub, Notifications.topic(user.id))

      assert {:ok, %{created: 1}} = Notifications.notify([user.id], attrs())
      assert_receive {:notification_created, user_id}
      assert user_id == user.id

      # Duplikat tidak broadcast.
      assert {:ok, %{created: 0}} = Notifications.notify([user.id], attrs())
      refute_receive {:notification_created, _}, 50
    end

    test "preferensi kategori mati: in-app tetap, delivery dilewati_preferensi tanpa job" do
      user = user_with_role_fixture("karyawan")
      assert Notifications.email_enabled?(user.id, "approval")
      {:ok, _} = Notifications.set_email_preference(user.id, "approval", false)
      refute Notifications.email_enabled?(user.id, "approval")
      assert Notifications.email_enabled?(user.id, "keputusan")

      assert {:ok, %{created: 1}} = Notifications.notify([user.id], attrs())
      assert [%Notification{}] = notifications_for(user.id)
      assert [%Delivery{status: "dilewati_preferensi"}] = deliveries_for(user.id)
      assert Repo.aggregate(Oban.Job, :count) == 0

      # Kategori lain tetap membuat delivery menunggu.
      assert {:ok, %{created: 1}} =
               Notifications.notify(
                 [user.id],
                 attrs(%{category: "keputusan", dedupe_key: "lain:1"})
               )

      assert [%Delivery{}, %Delivery{status: "menunggu"}] = deliveries_for(user.id)
    end

    test "mark_read hanya milik sendiri; mark_all_read + broadcast" do
      user = user_with_role_fixture("karyawan")
      other = user_with_role_fixture("karyawan")
      {:ok, _} = Notifications.notify([user.id], attrs())
      {:ok, _} = Notifications.notify([other.id], attrs())
      [mine] = notifications_for(user.id)
      [theirs] = notifications_for(other.id)

      assert {:ok, 0} = Notifications.mark_read(user.id, theirs.id)
      assert Notifications.unread_count(other.id) == 1

      Phoenix.PubSub.subscribe(Hris.PubSub, Notifications.topic(user.id))
      assert {:ok, 1} = Notifications.mark_read(user.id, mine.id)
      assert_receive {:notifications_read, _}
      assert Notifications.unread_count(user.id) == 0

      {:ok, _} = Notifications.notify([user.id], attrs(%{dedupe_key: "lain:2"}))
      assert {:ok, 1} = Notifications.mark_all_read(user.id)
      assert Notifications.unread_count(user.id) == 0
    end

    test "list_for_user filter belum dibaca + limit/offset" do
      user = user_with_role_fixture("karyawan")

      for i <- 1..3 do
        {:ok, _} = Notifications.notify([user.id], attrs(%{dedupe_key: "daftar:#{i}"}))
      end

      [first | _] = Notifications.list_for_user(user.id)
      {:ok, _} = Notifications.mark_read(user.id, first.id)

      assert length(Notifications.list_for_user(user.id)) == 3
      assert length(Notifications.list_for_user(user.id, unread: true)) == 2
      assert length(Notifications.list_for_user(user.id, limit: 2)) == 2
      assert length(Notifications.list_for_user(user.id, limit: 2, offset: 2)) == 1
    end
  end

  describe "users_with_permission/1" do
    test "termasuk role custom + System Admin, hanya aktif, unik" do
      hr = user_with_role_fixture("hr")
      admin = user_with_role_fixture("system_admin")
      _karyawan = user_with_role_fixture("karyawan")

      {:ok, custom_role} =
        %Role{}
        |> Role.changeset(%{name: "Penyetuju Lembur", slug: "penyetuju_lembur"})
        |> Repo.insert()

      {:ok, _} =
        %RolePermission{}
        |> RolePermission.changeset(%{role_id: custom_role.id, permission: "overtime.approve_hr"})
        |> Repo.insert()

      custom = user_with_role_fixture("karyawan")

      {:ok, custom} =
        custom
        |> Hris.Accounts.User.role_id_changeset(%{role_id: custom_role.id})
        |> Repo.update()

      inactive_hr = user_with_role_fixture("hr")
      {:ok, _} = inactive_hr |> Ecto.Changeset.change(%{status: "nonaktif"}) |> Repo.update()

      ids =
        "overtime.approve_hr"
        |> Authorization.users_with_permission()
        |> Enum.map(& &1.id)

      assert hr.id in ids
      assert admin.id in ids
      assert custom.id in ids
      refute inactive_hr.id in ids
      assert ids == Enum.uniq(ids)
    end
  end

  describe "UAT-15 lembur L1-L6" do
    test "ajukan -> atasan satu kabar; setujui atasan -> HR + kemajuan pemohon; tolak HR + alasan" do
      %{
        supervisor: supervisor,
        supervisor_user: supervisor_user,
        employee: employee,
        employee_user: employee_user
      } =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      assert {:ok, request} = Overtime.create_request(employee, valid_overtime_attributes())
      assert event_types_for(supervisor_user.id) == ["overtime_pending_supervisor"]
      assert event_types_for(hr_user.id) == []
      assert event_types_for(employee_user.id) == []

      assert {:ok, request} = Overtime.approve_supervisor(request, supervisor, supervisor_user)
      assert event_types_for(hr_user.id) == ["overtime_pending_hr"]
      assert event_types_for(employee_user.id) == ["overtime_approved_supervisor"]
      # Pelaku tidak menerima kabar tahap HR atas tindakannya.
      assert event_types_for(supervisor_user.id) == ["overtime_pending_supervisor"]

      assert {:ok, _request} = Overtime.reject_hr(request, hr_user, "Kuota bulan ini penuh")

      assert event_types_for(employee_user.id) == [
               "overtime_approved_supervisor",
               "overtime_rejected_hr"
             ]

      rejection = notifications_for(employee_user.id) |> List.last()
      assert rejection.body =~ "Kuota bulan ini penuh"
      assert rejection.path == "/lembur-saya"
      # HR pelaku tidak dikabari keputusannya sendiri.
      assert event_types_for(hr_user.id) == ["overtime_pending_hr"]
    end

    test "setujui HR -> pemohon; tolak atasan -> pemohon saja, HR tidak dikabari" do
      %{
        supervisor: supervisor,
        supervisor_user: supervisor_user,
        employee: employee,
        employee_user: employee_user
      } =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      {:ok, request} = Overtime.create_request(employee, valid_overtime_attributes())
      {:ok, request} = Overtime.approve_supervisor(request, supervisor, supervisor_user)
      {:ok, _} = Overtime.approve_hr(request, hr_user)
      assert List.last(event_types_for(employee_user.id)) == "overtime_approved_hr"

      {:ok, second} =
        Overtime.create_request(
          employee,
          valid_overtime_attributes(%{
            planned_start_at: jakarta_utc(~D[2026-12-16], ~T[16:00:00]),
            planned_end_at: jakarta_utc(~D[2026-12-16], ~T[18:00:00])
          })
        )

      hr_before = event_types_for(hr_user.id)
      {:ok, _} = Overtime.reject_supervisor(second, supervisor, supervisor_user, "Tidak mendesak")
      assert List.last(event_types_for(employee_user.id)) == "overtime_rejected_supervisor"
      assert event_types_for(hr_user.id) == hr_before
    end

    test "tanpa atasan -> pemegang overtime.approve_hr berpenanda Tanpa atasan" do
      %{hr_user: hr_user} = hr_user_and_employee()
      employee_user = user_with_role_fixture("karyawan")
      employee = employee_fixture(%{name: "Tanpa Atasan", user_id: employee_user.id})

      assert {:ok, _request} = Overtime.create_request(employee, valid_overtime_attributes())
      assert [notification] = notifications_for(hr_user.id)
      assert notification.event_type == "overtime_pending_hr"
      assert notification.body =~ "Tanpa atasan"
      assert event_types_for(employee_user.id) == []
    end

    test "atasan tanpa akun aktif -> dialihkan ke HR dengan penanda" do
      %{hr_user: hr_user} = hr_user_and_employee()
      supervisor = employee_fixture(%{name: "Atasan Tanpa Akun"})
      employee_user = user_with_role_fixture("karyawan")

      employee =
        employee_fixture(%{
          name: "Bawahan",
          user_id: employee_user.id,
          supervisor_id: supervisor.id
        })

      assert {:ok, request} = Overtime.create_request(employee, valid_overtime_attributes())
      assert request.status == "menunggu_atasan"
      assert [notification] = notifications_for(hr_user.id)
      assert notification.body =~ "Atasan Tanpa Akun belum punya akun aktif"
      assert notification.body =~ "menunggu tahap atasan"
    end

    test "pemohon pemegang permission tidak menerima kabar antrean sendiri" do
      %{hr_user: hr_user, hr_employee: hr_employee} = hr_user_and_employee()
      %{hr_user: other_hr} = hr_user_and_employee(%{name: "HR Lain"})

      # HR mengajukan lembur tanpa atasan -> antrean HR, tapi bukan ke dirinya.
      assert {:ok, _request} = Overtime.create_request(hr_employee, valid_overtime_attributes())
      assert event_types_for(hr_user.id) == []
      assert event_types_for(other_hr.id) == ["overtime_pending_hr"]
    end

    test "panggil ulang peristiwa yang sama tidak menggandakan (dedupe)" do
      %{supervisor_user: supervisor_user, employee: employee} = supervisor_and_employee()
      {:ok, request} = Overtime.create_request(employee, valid_overtime_attributes())

      result = Events.overtime_created(request)
      assert result.created == 0
      assert result.skipped_duplicate == 1
      assert length(notifications_for(supervisor_user.id)) == 1
      assert length(deliveries_for(supervisor_user.id)) == 1
    end
  end

  describe "UAT-16 cuti C1-C9 + koreksi K1-K3" do
    test "izin mendadak hanya atasan, tidak HR; setujui atasan final ke pemohon" do
      %{
        supervisor: supervisor,
        supervisor_user: supervisor_user,
        employee: employee,
        employee_user: employee_user
      } =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      assert {:ok, request} =
               Leave.create_request(
                 employee,
                 valid_leave_attributes(%{
                   leave_type: "izin_mendadak",
                   start_date: ~D[2026-12-22],
                   end_date: ~D[2026-12-22]
                 }),
                 ~D[2026-12-21]
               )

      assert event_types_for(supervisor_user.id) == ["leave_pending_supervisor"]
      assert event_types_for(hr_user.id) == []

      assert {:ok, request} = Leave.approve_supervisor(request, supervisor, supervisor_user)
      assert request.status == "disetujui"
      assert event_types_for(employee_user.id) == ["leave_approved_supervisor"]
      assert event_types_for(hr_user.id) == []
    end

    test "izin mendadak tanpa atasan -> HR; cuti tahunan dua tahap + tolak HR" do
      %{hr_user: hr_user} = hr_user_and_employee()
      employee_user = user_with_role_fixture("karyawan")
      employee = employee_fixture(%{name: "Tanpa Atasan", user_id: employee_user.id})

      assert {:ok, request} =
               Leave.create_request(
                 employee,
                 valid_leave_attributes(%{
                   leave_type: "izin_mendadak",
                   start_date: ~D[2026-12-22],
                   end_date: ~D[2026-12-22]
                 }),
                 ~D[2026-12-21]
               )

      assert [notification] = notifications_for(hr_user.id)
      assert notification.body =~ "Tanpa atasan"

      assert {:ok, _} = Leave.approve_hr(request, hr_user)
      assert event_types_for(employee_user.id) == ["leave_approved_hr"]
    end

    test "cuti sakit: isi hanya jenis + tanggal, tanpa alasan pengajuan" do
      %{supervisor_user: supervisor_user, employee: employee} = supervisor_and_employee()

      assert {:ok, _request} =
               Leave.create_request(
                 employee,
                 valid_leave_attributes(%{
                   leave_type: "sakit",
                   start_date: ~D[2026-12-22],
                   end_date: ~D[2026-12-23],
                   reason: "Alasan rahasia karyawan",
                   attachment: doctor_note()
                 }),
                 ~D[2026-12-21]
               )

      assert [notification] = notifications_for(supervisor_user.id)
      assert notification.body =~ "Cuti sakit"
      refute notification.body =~ "Alasan rahasia"
    end

    test "cuti tahunan: atasan -> HR + kemajuan; tolak atasan hanya pemohon" do
      %{
        supervisor: supervisor,
        supervisor_user: supervisor_user,
        employee: employee,
        employee_user: employee_user
      } =
        supervisor_and_employee()

      %{hr_user: hr_user} = hr_user_and_employee()

      {:ok, request} = Leave.create_request(employee, valid_leave_attributes(), ~D[2026-12-21])
      assert event_types_for(supervisor_user.id) == ["leave_pending_supervisor"]

      {:ok, request} = Leave.approve_supervisor(request, supervisor, supervisor_user)
      assert event_types_for(hr_user.id) == ["leave_pending_hr"]
      assert event_types_for(employee_user.id) == ["leave_approved_supervisor"]

      {:ok, _} = Leave.reject_hr(request, hr_user, "Jadwal produksi padat")
      assert List.last(event_types_for(employee_user.id)) == "leave_rejected_hr"
      assert List.last(notifications_for(employee_user.id)).body =~ "Jadwal produksi padat"
    end

    test "koreksi: pemegang attendance.correct dikabari, keputusan sampai pemohon" do
      %{hr_user: hr_user} = hr_user_and_employee()
      employee_user = user_with_role_fixture("karyawan")
      employee = employee_fixture(%{name: "Pengaju Koreksi", user_id: employee_user.id})

      assert {:ok, correction} =
               Attendance.submit_correction(employee, %{
                 attendance_date: ~D[2026-12-20],
                 requested_check_in_at: jakarta_utc(~D[2026-12-20], ~T[07:05:00]),
                 requested_check_out_at: jakarta_utc(~D[2026-12-20], ~T[15:05:00]),
                 reason: "Lupa check-in"
               })

      assert event_types_for(hr_user.id) == ["correction_submitted"]
      assert event_types_for(employee_user.id) == []

      assert {:ok, _} = Attendance.reject_correction(correction, hr_user, "Bukti tidak cukup")
      assert event_types_for(employee_user.id) == ["correction_rejected"]
      assert hd(notifications_for(employee_user.id)).body =~ "Bukti tidak cukup"
    end

    test "koreksi disetujui -> pemohon; pemohon pemegang permission dilewati saat pengajuan" do
      %{hr_user: hr_user, hr_employee: hr_employee} = hr_user_and_employee()
      %{hr_user: other_hr} = hr_user_and_employee(%{name: "HR Lain"})
      employee_user = user_with_role_fixture("karyawan")
      employee = employee_fixture(%{name: "Karyawan Koreksi", user_id: employee_user.id})

      {:ok, correction} =
        Attendance.submit_correction(employee, %{
          attendance_date: ~D[2026-12-20],
          requested_check_in_at: jakarta_utc(~D[2026-12-20], ~T[07:05:00]),
          requested_check_out_at: jakarta_utc(~D[2026-12-20], ~T[15:05:00]),
          reason: "Lupa check-in"
        })

      {:ok, _} = Attendance.approve_correction(correction, hr_user)
      assert event_types_for(employee_user.id) == ["correction_approved"]

      # HR mengajukan koreksi sendiri: kabar antrean tidak ke dirinya.
      {:ok, _own} =
        Attendance.submit_correction(hr_employee, %{
          attendance_date: ~D[2026-12-20],
          requested_check_in_at: jakarta_utc(~D[2026-12-20], ~T[07:05:00]),
          requested_check_out_at: jakarta_utc(~D[2026-12-20], ~T[15:05:00]),
          reason: "Lupa check-in"
        })

      assert event_types_for(hr_user.id) == ["correction_submitted"]
      assert "correction_submitted" in event_types_for(other_hr.id)
    end
  end

  describe "UAT-17 slip terbit P1" do
    test "tiap pemilik slip berkabar tanpa nominal; tanpa akun dilewati terhitung" do
      %{hr_user: hr_user} = hr_user_and_employee()

      owner_user = user_with_role_fixture("karyawan")
      owner = employee_fixture(%{name: "Pemilik Slip", user_id: owner_user.id})
      salary_config_fixture(owner)

      no_account = employee_fixture(%{name: "Tanpa Akun Slip"})
      salary_config_fixture(no_account)

      other_user = user_with_role_fixture("karyawan")
      _other = employee_fixture(%{name: "Bukan Pemilik", user_id: other_user.id})

      {:ok, run} = Payroll.create_run(2026, 12, hr_user)
      {:ok, %{generated: generated}} = Payroll.generate_payslips(run, hr_user)
      assert generated >= 2

      assert {:ok, published} = publish_via_approval!(run, hr_user)
      assert published.status == "published"

      assert [notification] = notifications_for(owner_user.id)
      assert notification.event_type == "payslip_published"
      assert notification.path == "/slip-gaji-saya"
      refute notification.body =~ "4.300.000"
      refute notification.body =~ "Rp"
      refute notification.title =~ "Rp"

      # Karyawan lain tanpa slip tidak menerima; HR pelaku tidak
      # menerima kabar slip orang lain (slipnya sendiri tidak ada
      # karena tanpa konfigurasi gaji).
      assert event_types_for(other_user.id) == []
      refute "payslip_published" in event_types_for(hr_user.id)

      # Publish ulang ditolak, tidak ada kabar ganda.
      assert {:error, :published} = Payroll.publish_run(published, hr_user)
      assert length(notifications_for(owner_user.id)) == 1

      # Tanpa akun terhitung di hasil peristiwa.
      payslips = Repo.all(from p in Payroll.Payslip, where: p.payroll_run_id == ^run.id)
      result = Events.payslips_published(published, payslips)
      assert result.skipped_without_account >= 1
      assert result.created == 0
    end
  end

  describe "transaksi §8.4" do
    test "kegagalan tulis notifikasi menggagalkan perubahan bisnis" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      {:ok, request} = Overtime.create_request(employee, valid_overtime_attributes())

      # Paksa kegagalan tulis: dedupe_key terlalu panjang divalidasi
      # changeset notifikasi di dalam transaksi yang sama.
      assert_raise Ecto.InvalidChangesetError, fn ->
        Notifications.transact(fn ->
          {:ok, updated} =
            request
            |> Overtime.Request.changeset(%{status: "menunggu_hr"})
            |> Repo.update()

          Notifications.notify(
            [supervisor_user.id],
            attrs(%{dedupe_key: String.duplicate("x", 201)})
          )

          {:ok, updated}
        end)
      end

      # Savepoint rollback: status pengajuan tidak berubah.
      assert Repo.get!(Overtime.Request, request.id).status == "menunggu_atasan"
      _ = supervisor
    end

    test "penerima kosong tidak menggagalkan keputusan bisnis" do
      # Karyawan tanpa akun + tanpa atasan + tidak ada HR: pengajuan
      # tetap berhasil, kabar antrean kosong adalah keadaan sah.
      employee = employee_fixture(%{name: "Sendiri"})
      assert {:ok, request} = Overtime.create_request(employee, valid_overtime_attributes())
      assert request.status == "menunggu_hr"
      assert Repo.aggregate(Notification, :count) == 0
    end
  end

  describe "document_expiring P4" do
    test "tipe + template per dokumen (pemicu Sprint 13 di worker Reminders)" do
      employee = employee_fixture(%{name: "Dokumen Uji"})

      document = %Hris.Documents.EmployeeDocument{
        id: 42,
        kind: "sertifikat",
        title: "K3",
        expires_on: ~D[2027-01-20]
      }

      template =
        Hris.Notifications.Templates.document_expiring(employee, document, 30, "/dokumen-saya")

      assert template.event_type == "document_expiring"
      assert template.category == "pengingat"
      assert template.path == "/dokumen-saya"
      assert template.dedupe_key == "document_expiring:42:2027-01-20"
      assert template.body =~ "Sertifikat — K3"
      assert "document_expiring" in Notifications.event_types()
    end
  end
end
