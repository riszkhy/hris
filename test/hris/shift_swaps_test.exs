defmodule Hris.ShiftSwapsTest do
  @moduledoc """
  Sprint 20 FR-18 tukar shift: tunjuk rekan + papan tawaran,
  tukar shift tanggal sama + tukar hari tanggal beda, alur
  rekan -> atasan (dua atasan/tanpa atasan HR/anti persetujuan
  diri), batas 24 jam/60 hari/kedaluwarsa 12 jam, departemen
  sama + jabatan peringatan, jeda <8 tolak 8-<11 peringatan,
  bentrok cuti/lembur/absensi/kontrak/offboarding/tukar aktif
  diperiksa ulang + slot unik konkurensi, jadwal berubah
  kedaluwarsa, efek assignment pecah segmen atomik berpenanda,
  batal pengaju/HR transaksi kebalikan, permission 36->38
  migrasi role live, notifikasi tukar_shift + H-1 tanpa alasan,
  laporan permission ganda + audit tanpa alasan.
  UAT-35/UAT-36 dipetakan di sini + LiveView test.
  """
  use Hris.DataCase, async: false
  use Oban.Testing, repo: Hris.Repo

  import Hris.EmployeesFixtures
  import Hris.ShiftSwapsFixtures

  alias Hris.{
    Attendance,
    Authorization,
    Employees,
    Notifications,
    Repo,
    Reports,
    Roles,
    Scheduling,
    Setting,
    ShiftSwaps
  }

  alias Hris.Notifications.Notification
  alias Hris.Scheduling.ShiftAssignment
  alias Hris.ShiftSwaps.{Request, Slot}

  defp notifications_for(user_id) do
    Repo.all(
      from n in Notification,
        where: n.recipient_user_id == ^user_id,
        order_by: [asc: n.id]
    )
  end

  defp event_types_for(user_id), do: Enum.map(notifications_for(user_id), & &1.event_type)

  defp assignment_on(employee_id, date),
    do: Scheduling.assignment_for_employee_on(employee_id, date)

  defp active_slots(request_id) do
    Repo.all(from s in Slot, where: s.request_id == ^request_id and s.active == true)
  end

  describe "permission baru (Sprint 20)" do
    test "41 permission, HR + System Admin bawaan dapat shift_swaps.view/manage, lain tidak" do
      assert length(Authorization.permission_keys()) == 41
      assert "shift_swaps.view" in Authorization.permission_keys()
      assert "shift_swaps.manage" in Authorization.permission_keys()

      hr = user_with_role_fixture("hr")
      admin = user_with_role_fixture("system_admin")
      atasan = user_with_role_fixture("atasan")
      karyawan = user_with_role_fixture("karyawan")

      assert ShiftSwaps.can_view_permission?(hr)
      assert ShiftSwaps.can_manage?(hr)
      assert ShiftSwaps.can_manage?(admin)
      refute ShiftSwaps.can_view_permission?(atasan)
      refute ShiftSwaps.can_view_permission?(karyawan)
    end

    test "migrasi menyisipkan 2 permission ke role lama, data lama utuh, rollback bersih" do
      ctx = org()
      admin = user_with_role_fixture("system_admin")
      Roles.seed_builtin!()

      {:ok, custom} =
        Setting.create_role(admin, %{
          "name" => "Lihat Saja Tukar",
          "slug" => "lihat_saja_tukar"
        })

      {:ok, _custom} = Setting.set_role_permissions(admin, custom, ["attendance.view"])

      {:ok, _} =
        Notifications.notify([admin.id], %{
          event_type: "offboarding_overdue_summary",
          category: "offboarding",
          title: "Kabar lama",
          body: "Isi kabar lama.",
          path: "/hr/offboarding",
          entity_type: "employee_offboarding",
          entity_id: nil,
          dedupe_key: "kabar-lama-tukar-test"
        })

      migration = Hris.Repo.Migrations.CreateShiftSwaps

      unless Code.ensure_loaded?(migration) do
        Code.require_file(
          "priv/repo/migrations/20261223130000_create_shift_swaps.exs",
          File.cwd!()
        )
      end

      run_migration = fn operation ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_223_130_000,
          migration,
          :forward,
          operation,
          operation,
          log: false
        )
      end

      run_migration.(:down)

      perms = fn slug ->
        slug |> Roles.get_role_by_slug!() |> Map.fetch!(:permissions) |> Enum.map(& &1.permission)
      end

      refute "shift_swaps.view" in perms.("hr")
      refute "shift_swaps.manage" in perms.("system_admin")
      # Penugasan lama utuh sesudah rollback (query mentah:
      # kolom swap_request_id ikut ter-rollback).
      assert Repo.exists?(
               from a in ShiftAssignment,
                 where: a.employee_id == ^ctx.a.employee.id,
                 select: a.id
             )

      assert [%Notification{category: "offboarding"}] = notifications_for(admin.id)

      run_migration.(:up)

      assert "shift_swaps.view" in perms.("hr")
      assert "shift_swaps.manage" in perms.("hr")
      assert "shift_swaps.view" in perms.("system_admin")
      assert "shift_swaps.manage" in perms.("system_admin")
      assert perms.("lihat_saja_tukar") == ["attendance.view"]
      assert perms.("atasan") == ["k3.report"]
      assert perms.("karyawan") == ["k3.report"]
      assert assignment_on(ctx.a.employee.id, ctx.date)
      assert Repo.aggregate(Request, :count) == 0

      # Up kedua kali idempoten untuk sisipan permission.
      run_migration.(:down)
      run_migration.(:up)
      assert "shift_swaps.view" in perms.("hr")
    end
  end

  describe "UAT-35 tunjuk rekan tukar shift tanggal sama" do
    test "A Pagi B Malam H+3: rekan setuju, atasan setuju, segmen tertukar berpenanda, check-in hasil" do
      today = Attendance.jakarta_today()
      date = Date.add(today, 3)
      now = jakarta_datetime(today, ~T[08:00:00])
      department = department_fixture()
      position = position_fixture()
      pagi = shift("Pagi", ~T[07:00:00], ~T[15:00:00])
      malam = shift("Malam", ~T[23:00:00], ~T[07:00:00])

      supervisor =
        person(
          %{name: "Atasan UAT35", department_id: department.id, position_id: position.id},
          "atasan"
        )

      a =
        person(%{
          name: "A Pagi UAT35",
          department_id: department.id,
          position_id: position.id,
          supervisor_id: supervisor.employee.id
        })

      b =
        person(%{
          name: "B Malam UAT35",
          department_id: department.id,
          position_id: position.id,
          supervisor_id: supervisor.employee.id
        })

      # Periode berbatas supaya jeda istirahat sah: A Pagi sampai
      # hari tukar, B Malam mulai hari tukar.
      assign(a.employee, pagi, Date.add(today, -10), date)
      assign(b.employee, malam, date)

      {:ok, request} =
        ShiftSwaps.create_request(
          a.user,
          %{
            "kind" => "shift",
            "requester_date" => Date.to_iso8601(date),
            "counterpart_id" => b.employee.id,
            "reason" => "Keperluan keluarga"
          },
          now: now
        )

      assert request.status == "menunggu_rekan"
      assert request.requester_shift_id == pagi.id
      assert request.counterpart_shift_id == malam.id
      assert "shift_swap_requested" in event_types_for(b.user.id)
      # Alasan tidak masuk notifikasi/email.
      refute Enum.any?(notifications_for(b.user.id), &String.contains?(&1.body, "Keperluan"))
      assert length(active_slots(request.id)) == 2

      {:ok, request} = ShiftSwaps.counterpart_decide(b.user, request.id, "setuju", nil, now: now)
      assert request.status == "menunggu_atasan"
      assert "shift_swap_pending_approval" in event_types_for(supervisor.user.id)
      assert "shift_swap_counterpart_approved" in event_types_for(a.user.id)

      # Periode berbatas membuat jeda kedua pihak >= 11 jam:
      # tanpa peringatan, atasan langsung menyetujui. (Jeda 8 jam
      # + konfirmasi wajib teruji di alur Pagi<->Sore harian.)
      assert request.warnings == []

      {:ok, request} =
        ShiftSwaps.approver_decide(supervisor.user, request.id, "setuju", %{}, now: now)

      assert request.status == "disetujui"
      assert "shift_swap_approved" in event_types_for(a.user.id)
      assert "shift_swap_approved" in event_types_for(b.user.id)

      # Segmen hari tukar tertukar + penanda; sebelum/sesudah utuh.
      a_day = assignment_on(a.employee.id, date)
      assert a_day.shift_id == malam.id
      assert a_day.swap_request_id == request.id
      assert a_day.effective_from == date and a_day.effective_until == date
      assert a_day.note =~ "Tukar shift ##{request.id} dengan B Malam UAT35"

      a_before = assignment_on(a.employee.id, Date.add(date, -1))
      assert a_before.shift_id == pagi.id
      assert a_before.effective_until == Date.add(date, -1)
      assert is_nil(a_before.swap_request_id)

      b_day = assignment_on(b.employee.id, date)
      assert b_day.shift_id == pagi.id
      assert b_day.swap_request_id == request.id

      b_after = assignment_on(b.employee.id, Date.add(date, 1))
      assert b_after.shift_id == malam.id
      assert b_after.effective_from == Date.add(date, 1)
      assert is_nil(b_after.effective_until)

      # Check-in B jam Pagi tanggal itu tepat waktu; A dini hari
      # sesudah Malam hasil tukar teratribusi tanggal mulai.
      {:ok, resolved_b} =
        Attendance.resolve_shift(b.employee.id, jakarta_datetime(date, ~T[06:55:00]))

      assert resolved_b.shift.id == pagi.id
      assert resolved_b.attendance_date == date

      assert Attendance.lateness_status(
               Attendance.to_jakarta(jakarta_datetime(date, ~T[07:10:00])),
               resolved_b.shift_start
             ) == "tepat_waktu"

      {:ok, resolved_a} =
        Attendance.resolve_shift(
          a.employee.id,
          jakarta_datetime(Date.add(date, 1), ~T[00:30:00])
        )

      assert resolved_a.shift.id == malam.id
      assert resolved_a.attendance_date == date

      # Riwayat lengkap + slot tetap aktif sampai selesai.
      actions = Enum.map(request.history_entries, & &1.action)
      assert "diajukan" in actions
      assert "rekan_setuju" in actions
      assert "disetujui" in actions
      assert length(active_slots(request.id)) == 2

      # Worker: lewat tanggal terakhir -> selesai, slot dilepas.
      assert ShiftSwaps.complete_due(Date.add(date, 1)) == 1
      assert Repo.get!(Request, request.id).status == "selesai"
      assert active_slots(request.id) == []
    end

    test "tukar hari tanggal beda: celah satu hari + segmen pengganti" do
      ctx = org()
      x = ctx.date
      y = Date.add(ctx.date, 2)

      # Atur ulang penugasan: A Pagi ..X, celah Y, resume Y+1;
      # B Sore ..X-1, celah X, Sore Y..
      Repo.delete_all(
        from a in ShiftAssignment, where: a.employee_id in ^[ctx.a.employee.id, ctx.b.employee.id]
      )

      assign(ctx.a.employee, ctx.pagi, Date.add(ctx.today, -10), x)
      assign(ctx.a.employee, ctx.pagi, Date.add(y, 1))
      assign(ctx.b.employee, ctx.sore, Date.add(ctx.today, -10), Date.add(x, -1))
      assign(ctx.b.employee, ctx.sore, y)

      {:ok, request} =
        ShiftSwaps.create_request(
          ctx.a.user,
          %{
            "kind" => "hari",
            "requester_date" => Date.to_iso8601(x),
            "counterpart_date" => Date.to_iso8601(y),
            "counterpart_id" => ctx.b.employee.id
          },
          now: ctx.now
        )

      {:ok, request} =
        ShiftSwaps.counterpart_decide(ctx.b.user, request.id, "setuju", nil, now: ctx.now)

      {:ok, request} =
        ShiftSwaps.approver_decide(
          ctx.supervisor.user,
          request.id,
          "setuju",
          %{"confirm_warnings" => "true"},
          now: ctx.now
        )

      assert request.status == "disetujui"
      # A libur X (celah), bekerja Sore Y berpenanda.
      assert is_nil(assignment_on(ctx.a.employee.id, x))
      a_y = assignment_on(ctx.a.employee.id, y)
      assert a_y.shift_id == ctx.sore.id and a_y.swap_request_id == request.id
      # B bekerja Pagi X berpenanda, libur Y (celah).
      b_x = assignment_on(ctx.b.employee.id, x)
      assert b_x.shift_id == ctx.pagi.id and b_x.swap_request_id == request.id
      assert is_nil(assignment_on(ctx.b.employee.id, y))
      # Segmen sesudah utuh.
      assert assignment_on(ctx.a.employee.id, Date.add(y, 1)).shift_id == ctx.pagi.id
      assert assignment_on(ctx.b.employee.id, Date.add(y, 1)).shift_id == ctx.sore.id
      assert length(active_slots(request.id)) == 4
    end

    test "tukar hari ditolak bila pengganti sudah terjadwal tanggal digantikan" do
      ctx = org()

      assert {:error, {:validation, messages}} =
               ShiftSwaps.create_request(
                 ctx.a.user,
                 %{
                   "kind" => "hari",
                   "requester_date" => Date.to_iso8601(ctx.date),
                   "counterpart_date" => Date.to_iso8601(Date.add(ctx.date, 2)),
                   "counterpart_id" => ctx.b.employee.id
                 },
                 now: ctx.now
               )

      assert Enum.any?(messages, &String.contains?(&1, "tukar hari hanya bila"))
    end
  end

  describe "UAT-36 papan tawaran + kegagalan aman" do
    test "tawaran diklaim rekan layak, klaim kedua ditolak, papan tanpa alasan/departemen lain" do
      ctx = org()

      c =
        person(%{
          name: "Citra Sore",
          department_id: ctx.department.id,
          position_id: ctx.position.id,
          supervisor_id: ctx.supervisor.employee.id
        })

      assign(c.employee, ctx.sore, Date.add(ctx.today, -10))

      other_dept = department_fixture()

      outsider =
        person(%{
          name: "Luar Departemen",
          department_id: other_dept.id,
          position_id: ctx.position.id,
          supervisor_id: ctx.supervisor.employee.id
        })

      assign(outsider.employee, ctx.sore, Date.add(ctx.today, -10))

      {:ok, offer} =
        ShiftSwaps.create_offer(
          ctx.a.user,
          %{
            "requester_date" => Date.to_iso8601(ctx.date),
            "accepted_kinds" => ["shift"],
            "reason" => "Alasan papan rahasia"
          },
          now: ctx.now
        )

      assert offer.status == "tawaran_terbuka"
      board = ShiftSwaps.list_board(c.employee, now: ctx.now)
      assert [%Request{id: id, reason: nil}] = board
      assert id == offer.id
      assert ShiftSwaps.list_board(outsider.employee, now: ctx.now) == []
      assert ShiftSwaps.list_board(ctx.a.employee, now: ctx.now) == []

      # Bentuk tidak diterima + klaim departemen lain ditolak.
      assert {:error, :kind_not_accepted} =
               ShiftSwaps.claim_offer(
                 c.user,
                 offer.id,
                 %{
                   "kind" => "hari",
                   "counterpart_date" => Date.to_iso8601(Date.add(ctx.date, 1))
                 },
                 now: ctx.now
               )

      assert {:error, {:validation, messages}} =
               ShiftSwaps.claim_offer(outsider.user, offer.id, %{"kind" => "shift"}, now: ctx.now)

      assert Enum.any?(messages, &String.contains?(&1, "departemen yang sama"))

      {:ok, claimed} =
        ShiftSwaps.claim_offer(ctx.b.user, offer.id, %{"kind" => "shift"}, now: ctx.now)

      assert claimed.status == "menunggu_atasan"
      assert claimed.counterpart_id == ctx.b.employee.id
      assert "shift_swap_offer_claimed" in event_types_for(ctx.a.user.id)
      assert "shift_swap_pending_approval" in event_types_for(ctx.supervisor.user.id)
      refute Enum.any?(notifications_for(ctx.a.user.id), &String.contains?(&1.body, "rahasia"))

      assert {:error, :offer_taken} =
               ShiftSwaps.claim_offer(c.user, offer.id, %{"kind" => "shift"}, now: ctx.now)
    end

    test "konkurensi klaim papan: dua klaim bersamaan hanya satu menang" do
      ctx = org()

      c =
        person(%{
          name: "Citra Sore",
          department_id: ctx.department.id,
          position_id: ctx.position.id,
          supervisor_id: ctx.supervisor.employee.id
        })

      assign(c.employee, ctx.sore, Date.add(ctx.today, -10))

      {:ok, offer} =
        ShiftSwaps.create_offer(
          ctx.a.user,
          %{"requester_date" => Date.to_iso8601(ctx.date), "accepted_kinds" => ["shift"]},
          now: ctx.now
        )

      results =
        [ctx.b.user, c.user]
        |> Enum.map(fn user ->
          Task.async(fn ->
            ShiftSwaps.claim_offer(user, offer.id, %{"kind" => "shift"}, now: ctx.now)
          end)
        end)
        |> Enum.map(&Task.await/1)

      assert Enum.count(results, &match?({:ok, _}, &1)) == 1
      assert Enum.count(results, &match?({:error, :offer_taken}, &1)) == 1
      assert Repo.get!(Request, offer.id).status == "menunggu_atasan"
    end

    test "konkurensi slot: dua pengajuan karyawan+tanggal sama hanya satu lolos" do
      ctx = org()

      c =
        person(%{
          name: "Citra Sore",
          department_id: ctx.department.id,
          position_id: ctx.position.id,
          supervisor_id: ctx.supervisor.employee.id
        })

      assign(c.employee, ctx.sore, Date.add(ctx.today, -10))

      params = fn counterpart_id ->
        %{
          "kind" => "shift",
          "requester_date" => Date.to_iso8601(ctx.date),
          "counterpart_id" => counterpart_id
        }
      end

      results =
        [ctx.b.employee.id, c.employee.id]
        |> Enum.map(fn counterpart_id ->
          Task.async(fn ->
            ShiftSwaps.create_request(ctx.a.user, params.(counterpart_id), now: ctx.now)
          end)
        end)
        |> Enum.map(&Task.await/1)

      assert Enum.count(results, &match?({:ok, _}, &1)) == 1
      assert Enum.count(results, &match?({:error, {:validation, _}}, &1)) == 1
      assert Repo.aggregate(Request, :count) == 1

      # Pagar database langsung: slot aktif ganda ditolak partial unique.
      request = Repo.one!(Request)

      assert {:error, _changeset} =
               %Slot{}
               |> Slot.changeset(%{
                 request_id: request.id,
                 employee_id: ctx.a.employee.id,
                 date: ctx.date,
                 active: true
               })
               |> Repo.insert()
    end

    test "maks 3 tawaran terbuka per karyawan" do
      ctx = org()

      for offset <- [3, 4, 5] do
        assert {:ok, _} =
                 ShiftSwaps.create_offer(
                   ctx.a.user,
                   %{
                     "requester_date" => Date.to_iso8601(Date.add(ctx.today, offset)),
                     "accepted_kinds" => ["shift", "hari"]
                   },
                   now: ctx.now
                 )
      end

      assert {:error, {:validation, messages}} =
               ShiftSwaps.create_offer(
                 ctx.a.user,
                 %{
                   "requester_date" => Date.to_iso8601(Date.add(ctx.today, 6)),
                   "accepted_kinds" => ["shift"]
                 },
                 now: ctx.now
               )

      assert Enum.any?(messages, &String.contains?(&1, "maks 3 tawaran"))
    end

    test "bentrok cuti disetujui tolak keras; jeda Malam->Pagi 0 jam tolak keras" do
      ctx = org()

      {:ok, _leave} =
        %Hris.Leave.Request{}
        |> Hris.Leave.Request.changeset(%{
          employee_id: ctx.b.employee.id,
          supervisor_id: ctx.supervisor.employee.id,
          leave_type: "tahunan",
          start_date: ctx.date,
          end_date: ctx.date,
          days: 1,
          reason: "Cuti uji",
          status: "disetujui"
        })
        |> Repo.insert()

      assert {:error, {:validation, messages}} =
               ShiftSwaps.create_request(
                 ctx.a.user,
                 %{
                   "kind" => "shift",
                   "requester_date" => Date.to_iso8601(ctx.date),
                   "counterpart_id" => ctx.b.employee.id
                 },
                 now: ctx.now
               )

      assert Enum.any?(messages, &String.contains?(&1, "cuti/izin disetujui"))

      # Jeda 0: A Pagi harian <-> B Malam harian.
      ctx2 = org()
      Repo.delete_all(from a in ShiftAssignment, where: a.employee_id == ^ctx2.b.employee.id)
      assign(ctx2.b.employee, ctx2.malam, Date.add(ctx2.today, -10))

      assert {:error, {:validation, messages2}} =
               ShiftSwaps.create_request(
                 ctx2.a.user,
                 %{
                   "kind" => "shift",
                   "requester_date" => Date.to_iso8601(ctx2.date),
                   "counterpart_id" => ctx2.b.employee.id
                 },
                 now: ctx2.now
               )

      assert Enum.any?(messages2, &String.contains?(&1, "jeda istirahat"))
    end

    test "jadwal berubah di tengah proses: kedaluwarsa tanpa mengubah penugasan" do
      ctx = org()
      request = pending_approver_fixture(ctx)

      # HR mengubah shift B menjadi Malam sesudah snapshot.
      b_assignment = assignment_on(ctx.b.employee.id, ctx.date)
      {:ok, _} = Scheduling.update_assignment(b_assignment, %{shift_id: ctx.malam.id})

      assert {:error, :expired} =
               ShiftSwaps.approver_decide(
                 ctx.supervisor.user,
                 request.id,
                 "setuju",
                 %{"confirm_warnings" => "true"},
                 now: ctx.now
               )

      expired = Repo.get!(Request, request.id)
      assert expired.status == "kedaluwarsa"
      assert expired.expired_reason == "jadwal berubah"
      assert active_slots(request.id) == []
      # Penugasan tidak tertukar diam-diam.
      assert assignment_on(ctx.a.employee.id, ctx.date).shift_id == ctx.pagi.id
      assert assignment_on(ctx.b.employee.id, ctx.date).shift_id == ctx.malam.id
      assert "shift_swap_expired" in event_types_for(ctx.a.user.id)
      assert "shift_swap_expired" in event_types_for(ctx.b.user.id)
    end

    test "pembatalan HR atas disetujui mengembalikan shift asal; pengaju batal sebelum setuju" do
      ctx = org()
      request = approved_fixture(ctx)
      assert assignment_on(ctx.a.employee.id, ctx.date).shift_id == ctx.sore.id
      assert assignment_on(ctx.b.employee.id, ctx.date).shift_id == ctx.pagi.id

      assert {:error, :reason_required} =
               ShiftSwaps.hr_cancel(ctx.hr, request.id, "", now: ctx.now)

      {:ok, cancelled} =
        ShiftSwaps.hr_cancel(ctx.hr, request.id, "Kebutuhan produksi berubah", now: ctx.now)

      assert cancelled.status == "dibatalkan"
      assert assignment_on(ctx.a.employee.id, ctx.date).shift_id == ctx.pagi.id
      assert assignment_on(ctx.b.employee.id, ctx.date).shift_id == ctx.sore.id
      assert is_nil(assignment_on(ctx.a.employee.id, ctx.date).swap_request_id)
      assert active_slots(request.id) == []
      assert "shift_swap_cancelled" in event_types_for(ctx.a.user.id)

      # Pengaju membatalkan sebelum disetujui atasan.
      ctx2 = org()
      request2 = request_fixture(ctx2)

      {:ok, cancelled2} =
        ShiftSwaps.cancel_by_requester(ctx2.a.user, request2.id, nil, now: ctx2.now)

      assert cancelled2.status == "dibatalkan"
      assert "shift_swap_cancelled" in event_types_for(ctx2.b.user.id)

      # Sesudah shift hasil tukar mulai HR tidak bisa membatalkan.
      ctx3 = org()
      request3 = approved_fixture(ctx3)
      after_start = jakarta_datetime(ctx3.date, ~T[08:00:00])

      assert {:error, :already_started} =
               ShiftSwaps.hr_cancel(ctx3.hr, request3.id, "Terlambat", now: after_start)
    end

    test "pengajuan tak tuntas 12 jam sebelum shift kedaluwarsa + kabar pihak" do
      ctx = org()
      request = pending_approver_fixture(ctx)
      # Shift paling awal hasil tukar Pagi ctx.date 07.00; batas
      # kedaluwarsa H-1 19.00 WIB.
      assert request.expires_at == jakarta_datetime(Date.add(ctx.date, -1), ~T[19:00:00])

      result =
        ShiftSwaps.run_daily(
          Date.add(ctx.date, -1),
          DateTime.add(request.expires_at, 60, :second)
        )

      assert result.expired == 1
      assert Repo.get!(Request, request.id).status == "kedaluwarsa"
      assert active_slots(request.id) == []
      assert "shift_swap_expired" in event_types_for(ctx.a.user.id)
      assert "shift_swap_expired" in event_types_for(ctx.b.user.id)
      # Idempoten.
      assert ShiftSwaps.expire_due(DateTime.add(request.expires_at, 120, :second)) == 0
    end
  end

  describe "alur penilai" do
    test "dua atasan berbeda keduanya harus setuju; tolak satu mengakhiri" do
      ctx = org()

      supervisor2 =
        person(
          %{name: "Atasan Kedua", department_id: ctx.department.id, position_id: ctx.position.id},
          "atasan"
        )

      {:ok, _} =
        Employees.update_employee(ctx.b.employee, %{supervisor_id: supervisor2.employee.id})

      request = pending_approver_fixture(ctx)
      assert request.approver1_employee_id == ctx.supervisor.employee.id
      assert request.approver2_employee_id == supervisor2.employee.id
      assert "shift_swap_pending_approval" in event_types_for(supervisor2.user.id)

      {:ok, request} =
        ShiftSwaps.approver_decide(
          ctx.supervisor.user,
          request.id,
          "setuju",
          %{"confirm_warnings" => "true"},
          now: ctx.now
        )

      assert request.status == "menunggu_atasan"
      assert assignment_on(ctx.a.employee.id, ctx.date).shift_id == ctx.pagi.id

      # Penolakan beralasan wajib.
      assert {:error, :reason_required} =
               ShiftSwaps.approver_decide(supervisor2.user, request.id, "tolak", %{},
                 now: ctx.now
               )

      {:ok, request} =
        ShiftSwaps.approver_decide(
          supervisor2.user,
          request.id,
          "tolak",
          %{"reason" => "Keterampilan belum setara"},
          now: ctx.now
        )

      assert request.status == "ditolak_atasan"
      assert active_slots(request.id) == []
      assert "shift_swap_rejected" in event_types_for(ctx.a.user.id)
    end

    test "tanpa atasan masuk antrean HR; HR tidak menggantikan atasan yang ada" do
      ctx = org()
      {:ok, _} = Employees.update_employee(ctx.a.employee, %{supervisor_id: nil})
      request = pending_approver_fixture(ctx)
      assert request.approver1_is_hr
      assert request.approver2_employee_id == ctx.supervisor.employee.id
      assert "shift_swap_pending_approval" in event_types_for(ctx.hr.id)

      {:ok, request} =
        ShiftSwaps.approver_decide(ctx.hr, request.id, "setuju", %{"confirm_warnings" => "true"},
          now: ctx.now
        )

      assert request.status == "menunggu_atasan"

      {:ok, request} =
        ShiftSwaps.approver_decide(
          ctx.supervisor.user,
          request.id,
          "setuju",
          %{"confirm_warnings" => "true"},
          now: ctx.now
        )

      assert request.status == "disetujui"

      # Atasan ada: HR bukan penilai.
      ctx2 = org()
      request2 = pending_approver_fixture(ctx2)

      assert {:error, :unauthorized} =
               ShiftSwaps.approver_decide(
                 ctx2.hr,
                 request2.id,
                 "setuju",
                 %{"confirm_warnings" => "true"},
                 now: ctx2.now
               )
    end

    test "persetujuan diri terblokir: atasan adalah rekan -> slot HR" do
      ctx = org()
      # Atasan A adalah B (rekan sendiri).
      {:ok, _} = Employees.update_employee(ctx.a.employee, %{supervisor_id: ctx.b.employee.id})
      request = pending_approver_fixture(ctx)
      assert request.approver1_is_hr

      assert {:error, :unauthorized} =
               ShiftSwaps.approver_decide(
                 ctx.b.user,
                 request.id,
                 "setuju",
                 %{"confirm_warnings" => "true"},
                 now: ctx.now
               )

      assert {:error, :unauthorized} =
               ShiftSwaps.approver_decide(
                 ctx.a.user,
                 request.id,
                 "setuju",
                 %{"confirm_warnings" => "true"},
                 now: ctx.now
               )

      {:ok, request} =
        ShiftSwaps.approver_decide(ctx.hr, request.id, "setuju", %{"confirm_warnings" => "true"},
          now: ctx.now
        )

      # Slot kedua atasan B (supervisor) masih harus setuju.
      if request.status == "menunggu_atasan" do
        {:ok, request} =
          ShiftSwaps.approver_decide(
            ctx.supervisor.user,
            request.id,
            "setuju",
            %{"confirm_warnings" => "true"},
            now: ctx.now
          )

        assert request.status == "disetujui"
      else
        assert request.status == "disetujui"
      end
    end

    test "rekan menolak alasan opsional terlihat pengaju; orang lain tidak bisa memutuskan" do
      ctx = org()
      request = request_fixture(ctx)

      assert {:error, :unauthorized} =
               ShiftSwaps.counterpart_decide(ctx.a.user, request.id, "setuju", nil, now: ctx.now)

      {:ok, request} =
        ShiftSwaps.counterpart_decide(ctx.b.user, request.id, "tolak", "Sudah ada acara",
          now: ctx.now
        )

      assert request.status == "ditolak_rekan"
      assert request.counterpart_rejection_reason == "Sudah ada acara"
      assert active_slots(request.id) == []
      assert "shift_swap_counterpart_rejected" in event_types_for(ctx.a.user.id)
    end
  end

  describe "syarat & bentrok §5" do
    test "departemen beda tolak; jabatan beda peringatan; shift sama tolak; tanpa akun tolak" do
      ctx = org()
      other_dept = department_fixture()
      other_position = position_fixture()

      outsider =
        person(%{
          name: "Beda Departemen",
          department_id: other_dept.id,
          position_id: ctx.position.id,
          supervisor_id: ctx.supervisor.employee.id
        })

      assign(outsider.employee, ctx.sore, Date.add(ctx.today, -10))

      assert {:error, {:validation, messages}} =
               ShiftSwaps.preview(
                 ctx.a.user,
                 %{
                   "kind" => "shift",
                   "requester_date" => Date.to_iso8601(ctx.date),
                   "counterpart_id" => outsider.employee.id
                 },
                 now: ctx.now
               )

      assert Enum.any?(messages, &String.contains?(&1, "departemen yang sama"))

      diff_position =
        person(%{
          name: "Beda Jabatan",
          department_id: ctx.department.id,
          position_id: other_position.id,
          supervisor_id: ctx.supervisor.employee.id
        })

      assign(diff_position.employee, ctx.sore, Date.add(ctx.today, -10))

      assert {:ok, info} =
               ShiftSwaps.preview(
                 ctx.a.user,
                 %{
                   "kind" => "shift",
                   "requester_date" => Date.to_iso8601(ctx.date),
                   "counterpart_id" => diff_position.employee.id
                 },
                 now: ctx.now
               )

      assert Enum.any?(info.warnings, &(&1["code"] == "jabatan_berbeda"))

      same_shift =
        person(%{
          name: "Sama Pagi",
          department_id: ctx.department.id,
          position_id: ctx.position.id,
          supervisor_id: ctx.supervisor.employee.id
        })

      assign(same_shift.employee, ctx.pagi, Date.add(ctx.today, -10))

      assert {:error, {:validation, messages2}} =
               ShiftSwaps.preview(
                 ctx.a.user,
                 %{
                   "kind" => "shift",
                   "requester_date" => Date.to_iso8601(ctx.date),
                   "counterpart_id" => same_shift.employee.id
                 },
                 now: ctx.now
               )

      assert Enum.any?(messages2, &String.contains?(&1, "shift kedua pihak sama"))

      no_account =
        person(%{
          name: "Tanpa Akun",
          department_id: ctx.department.id,
          position_id: ctx.position.id,
          supervisor_id: ctx.supervisor.employee.id,
          account: false
        })

      assign(no_account.employee, ctx.sore, Date.add(ctx.today, -10))

      assert {:error, {:validation, messages3}} =
               ShiftSwaps.preview(
                 ctx.a.user,
                 %{
                   "kind" => "shift",
                   "requester_date" => Date.to_iso8601(ctx.date),
                   "counterpart_id" => no_account.employee.id
                 },
                 now: ctx.now
               )

      assert Enum.any?(messages3, &String.contains?(&1, "belum punya akun aktif"))
    end

    test "batas 24 jam, 60 hari, tanggal lampau" do
      ctx = org()

      for {date, fragment} <- [
            {Date.add(ctx.today, 1), "24 jam"},
            {Date.add(ctx.today, 61), "60 hari"},
            {ctx.today, "sesudah hari ini"}
          ] do
        assert {:error, {:validation, messages}} =
                 ShiftSwaps.preview(
                   ctx.a.user,
                   %{
                     "kind" => "shift",
                     "requester_date" => Date.to_iso8601(date),
                     "counterpart_id" => ctx.b.employee.id
                   },
                   now: ctx.now
                 )

        assert Enum.any?(messages, &String.contains?(&1, fragment)),
               "tanggal #{date}: #{inspect(messages)}"
      end
    end

    test "kontrak berakhir, offboarding, absensi, lembur disetujui: tolak keras" do
      ctx = org()

      {:ok, _} =
        Employees.update_employee(ctx.b.employee, %{
          status: "kontrak",
          contract_until: Date.add(ctx.date, -1)
        })

      assert {:error, {:validation, messages}} =
               ShiftSwaps.preview(
                 ctx.a.user,
                 %{
                   "kind" => "shift",
                   "requester_date" => Date.to_iso8601(ctx.date),
                   "counterpart_id" => ctx.b.employee.id
                 },
                 now: ctx.now
               )

      assert Enum.any?(messages, &String.contains?(&1, "kontrak"))

      ctx2 = org()

      {:ok, _} =
        %Hris.Offboarding.EmployeeOffboarding{}
        |> Hris.Offboarding.EmployeeOffboarding.changeset(%{
          employee_id: ctx2.b.employee.id,
          exit_type: "resign",
          notice_on: ctx2.today,
          effective_on: Date.add(ctx2.date, -1),
          status: "berjalan",
          snapshot_name: ctx2.b.employee.name
        })
        |> Repo.insert()

      assert {:error, {:validation, messages2}} =
               ShiftSwaps.preview(
                 ctx2.a.user,
                 %{
                   "kind" => "shift",
                   "requester_date" => Date.to_iso8601(ctx2.date),
                   "counterpart_id" => ctx2.b.employee.id
                 },
                 now: ctx2.now
               )

      assert Enum.any?(messages2, &String.contains?(&1, "offboarding"))

      ctx3 = org()

      {:ok, _} =
        %Attendance.Attendance{}
        |> Attendance.Attendance.changeset(%{
          employee_id: ctx3.b.employee.id,
          attendance_date: ctx3.date,
          check_in_at: jakarta_datetime(ctx3.date, ~T[15:00:00]),
          status: "tepat_waktu"
        })
        |> Repo.insert()

      assert {:error, {:validation, messages3}} =
               ShiftSwaps.preview(
                 ctx3.a.user,
                 %{
                   "kind" => "shift",
                   "requester_date" => Date.to_iso8601(ctx3.date),
                   "counterpart_id" => ctx3.b.employee.id
                 },
                 now: ctx3.now
               )

      assert Enum.any?(messages3, &String.contains?(&1, "absensi tercatat"))

      ctx4 = org()

      # Lembur disetujui B tumpang tindih shift hasil tukar Pagi.
      {:ok, _} =
        %Hris.Overtime.Request{}
        |> Hris.Overtime.Request.changeset(%{
          employee_id: ctx4.b.employee.id,
          supervisor_id: ctx4.supervisor.employee.id,
          planned_start_at: jakarta_datetime(ctx4.date, ~T[08:00:00]),
          planned_end_at: jakarta_datetime(ctx4.date, ~T[10:00:00]),
          reason: "Lembur uji",
          rate_mode: "per_jam",
          day_type: "biasa",
          status: "disetujui"
        })
        |> Repo.insert()

      assert {:error, {:validation, messages4}} =
               ShiftSwaps.preview(
                 ctx4.a.user,
                 %{
                   "kind" => "shift",
                   "requester_date" => Date.to_iso8601(ctx4.date),
                   "counterpart_id" => ctx4.b.employee.id
                 },
                 now: ctx4.now
               )

      assert Enum.any?(messages4, &String.contains?(&1, "lembur disetujui"))
    end

    test "cuti/lembur menunggu + pelatihan bentrok: peringatan" do
      ctx = org()

      {:ok, _} =
        %Hris.Leave.Request{}
        |> Hris.Leave.Request.changeset(%{
          employee_id: ctx.b.employee.id,
          supervisor_id: ctx.supervisor.employee.id,
          leave_type: "tahunan",
          start_date: ctx.date,
          end_date: ctx.date,
          days: 1,
          reason: "Cuti menunggu",
          status: "menunggu_atasan"
        })
        |> Repo.insert()

      {:ok, _} =
        %Hris.Overtime.Request{}
        |> Hris.Overtime.Request.changeset(%{
          employee_id: ctx.a.employee.id,
          supervisor_id: ctx.supervisor.employee.id,
          planned_start_at: jakarta_datetime(ctx.date, ~T[16:00:00]),
          planned_end_at: jakarta_datetime(ctx.date, ~T[18:00:00]),
          reason: "Lembur menunggu",
          rate_mode: "per_jam",
          day_type: "biasa",
          status: "menunggu_atasan"
        })
        |> Repo.insert()

      catalog = Hris.TrainingFixtures.catalog_fixture(ctx.hr)

      session =
        Hris.TrainingFixtures.session_fixture(ctx.hr, %{
          catalog: catalog,
          starts_at: jakarta_datetime(ctx.date, ~T[16:00:00]),
          ends_at: jakarta_datetime(ctx.date, ~T[18:00:00]),
          capacity: 5
        })

      _participant = Hris.TrainingFixtures.participant_fixture(ctx.hr, session, ctx.a.employee)

      assert {:ok, info} =
               ShiftSwaps.preview(
                 ctx.a.user,
                 %{
                   "kind" => "shift",
                   "requester_date" => Date.to_iso8601(ctx.date),
                   "counterpart_id" => ctx.b.employee.id
                 },
                 now: ctx.now
               )

      codes = Enum.map(info.warnings, & &1["code"])
      assert "cuti_menunggu" in codes
      assert "lembur_menunggu" in codes
      assert "pelatihan_bentrok" in codes
      assert "jeda_istirahat" in codes
    end

    test "bentrok diperiksa ulang saat atasan setuju (cuti baru disetujui)" do
      ctx = org()
      request = pending_approver_fixture(ctx)

      {:ok, _} =
        %Hris.Leave.Request{}
        |> Hris.Leave.Request.changeset(%{
          employee_id: ctx.b.employee.id,
          supervisor_id: ctx.supervisor.employee.id,
          leave_type: "tahunan",
          start_date: ctx.date,
          end_date: ctx.date,
          days: 1,
          reason: "Cuti susulan",
          status: "disetujui"
        })
        |> Repo.insert()

      assert {:error, {:validation, messages}} =
               ShiftSwaps.approver_decide(
                 ctx.supervisor.user,
                 request.id,
                 "setuju",
                 %{"confirm_warnings" => "true"},
                 now: ctx.now
               )

      assert Enum.any?(messages, &String.contains?(&1, "cuti/izin disetujui"))
      assert Repo.get!(Request, request.id).status == "menunggu_atasan"
    end
  end

  describe "otorisasi, notifikasi, laporan" do
    test "matriks lihat: pihak/atasan/HR boleh, orang luar ditolak" do
      ctx = org()
      request = request_fixture(ctx)
      outsider = person(%{name: "Orang Luar", department_id: ctx.department.id})

      assert {:ok, _} = ShiftSwaps.get_for_user(ctx.a.user, request.id)
      assert {:ok, _} = ShiftSwaps.get_for_user(ctx.b.user, request.id)
      assert {:ok, _} = ShiftSwaps.get_for_user(ctx.supervisor.user, request.id)
      assert {:ok, _} = ShiftSwaps.get_for_user(ctx.hr, request.id)
      assert {:error, :unauthorized} = ShiftSwaps.get_for_user(outsider.user, request.id)
      assert {:error, :not_found} = ShiftSwaps.get_for_user(ctx.a.user, 999_999)
    end

    test "pengingat H-1 ke kedua pihak idempoten + preferensi email kategori" do
      ctx = org()
      tomorrow = Date.add(ctx.today, 1)
      early_now = jakarta_datetime(Date.add(ctx.today, -2), ~T[08:00:00])

      {:ok, request} =
        ShiftSwaps.create_request(
          ctx.a.user,
          %{
            "kind" => "shift",
            "requester_date" => Date.to_iso8601(tomorrow),
            "counterpart_id" => ctx.b.employee.id
          },
          now: early_now
        )

      {:ok, request} =
        ShiftSwaps.counterpart_decide(ctx.b.user, request.id, "setuju", nil, now: early_now)

      {:ok, request} =
        ShiftSwaps.approver_decide(
          ctx.supervisor.user,
          request.id,
          "setuju",
          %{"confirm_warnings" => "true"},
          now: early_now
        )

      assert request.status == "disetujui"

      # Preferensi email tukar_shift mati untuk A.
      {:ok, _} = Notifications.set_email_preference(ctx.a.user.id, "tukar_shift", false)
      assert Notifications.email_preferences(ctx.a.user.id)["tukar_shift"] == false

      assert ShiftSwaps.send_h1_reminders(ctx.today) == 2
      assert ShiftSwaps.send_h1_reminders(ctx.today) == 0
      assert "shift_swap_reminder" in event_types_for(ctx.a.user.id)
      assert "shift_swap_reminder" in event_types_for(ctx.b.user.id)

      reminder_a =
        Enum.find(notifications_for(ctx.a.user.id), &(&1.event_type == "shift_swap_reminder"))

      assert reminder_a.category == "tukar_shift"
      refute String.contains?(reminder_a.email_body, "rahasia")

      delivery =
        Repo.one!(
          from d in Hris.Notifications.Delivery,
            where: d.notification_id == ^reminder_a.id
        )

      assert delivery.status == "dilewati_preferensi"
    end

    test "laporan tukar_shift permission ganda, audit, tanpa alasan" do
      ctx = org()
      request = approved_fixture(ctx)
      assert Reports.permissions_for("tukar_shift") == ["reports.export", "shift_swaps.view"]

      params = %{
        "format" => "csv",
        "dataset" => "daftar",
        "date_from" => Date.to_iso8601(ctx.today),
        "date_to" => Date.to_iso8601(Date.add(ctx.today, 30))
      }

      assert {:ok, built} = Reports.build_file("tukar_shift", params, ctx.hr)
      assert built.binary =~ "Andi Pagi"
      assert built.binary =~ "Budi Sore"
      refute built.binary =~ "Alasan rahasia uji"

      logs = Reports.log_export!(ctx.hr, built)
      assert [%{report: "tukar_shift"}] = logs

      assert {:ok, pdf} =
               Reports.build_file(
                 "tukar_shift",
                 %{params | "format" => "pdf", "dataset" => nil},
                 ctx.hr
               )

      assert [%{key: "tukar_shift_distribusi"}] = pdf.datasets

      assert {:ok, xlsx} =
               Reports.build_file(
                 "tukar_shift",
                 %{params | "format" => "xlsx", "dataset" => nil},
                 ctx.hr
               )

      assert length(xlsx.datasets) == 2
      _ = request
    end

    test "panel dashboard + ringkasan karyawan" do
      ctx = org()
      _request = pending_approver_fixture(ctx)
      panel = ShiftSwaps.dashboard_panel(ctx.today)
      assert panel.waiting_atasan == 1
      assert panel.waiting_atasan_stale == 0

      summary_b = ShiftSwaps.summary_for_employee(ctx.b.employee, today: ctx.today)
      assert summary_b.waiting_me == 0
    end
  end
end
