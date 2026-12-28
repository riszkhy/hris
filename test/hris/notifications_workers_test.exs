defmodule Hris.NotificationsWorkersTest do
  @moduledoc """
  Sprint 12 FR-10: worker email (UAT-22), pengingat terjadwal
  (UAT-18 kontrak, UAT-21 carryover, Harian 21, antrean, retensi,
  email tertunda), dan perluasan CutoffReminder (P2).
  """
  use Hris.DataCase, async: false
  use Oban.Testing, repo: Hris.Repo

  import Hris.EmployeesFixtures
  import Hris.LeaveFixtures
  import Hris.OvertimeFixtures

  alias Hris.Notifications
  alias Hris.Notifications.{Delivery, Notification}
  alias Hris.Notifications.Workers.{EmailDelivery, Reminders}
  alias Hris.Overtime
  alias Hris.Payroll.Workers.CutoffReminder

  defmodule FailingAdapter do
    @moduledoc "Adapter Swoosh uji yang selalu gagal (simulasi galat provider)."
    @behaviour Swoosh.Adapter
    def deliver(_email, _config), do: {:error, "provider menolak"}
    def deliver_many(_emails, _config), do: {:error, "provider menolak"}
    def validate_config(_config), do: :ok
  end

  defp attrs(overrides) do
    Map.merge(
      %{
        event_type: "overtime_pending_supervisor",
        category: "approval",
        title: "Pengajuan lembur menunggu persetujuan",
        body: "Pengajuan lembur Bawahan Uji tanggal 15 Desember 2026 menunggu persetujuan Anda.",
        path: "/atasan/lembur",
        entity_type: "overtime_request",
        entity_id: 1,
        dedupe_key: "overtime_pending_supervisor:1"
      },
      overrides
    )
  end

  defp notify_one(user, overrides \\ %{}) do
    {:ok, %{created: 1}} = Notifications.notify([user.id], attrs(overrides))
    Repo.one!(from d in Delivery, where: d.recipient_user_id == ^user.id)
  end

  defp put_mailer_adapter(adapter) do
    previous = Application.get_env(:hris, Hris.Mailer)
    Application.put_env(:hris, Hris.Mailer, adapter: adapter)
    on_exit(fn -> Application.put_env(:hris, Hris.Mailer, previous) end)
  end

  # Ringkasan Sprint 22 (pajak/koreksi mingguan) dikecualikan: test di
  # berkas ini menghitung pengingat modulnya sendiri.
  defp notifications_for(user_id) do
    Repo.all(
      from n in Notification,
        where:
          n.recipient_user_id == ^user_id and
            n.event_type not in ["tax_completeness_summary", "correction_queue_weekly_summary"],
        order_by: [asc: n.id]
    )
  end

  describe "UAT-22 email worker" do
    test "mailer terkonfigurasi (Test): email terkirim subjek [HRIS] + tautan absolut" do
      user = user_with_role_fixture("karyawan")
      employee_fixture(%{name: "Penerima Email", user_id: user.id})
      delivery = notify_one(user)

      assert :ok = perform_job(EmailDelivery, %{"delivery_id" => delivery.id})

      assert_received {:email, email}
      assert email.subject == "[HRIS] Pengajuan lembur menunggu persetujuan"
      assert email.text_body =~ "Halo Penerima Email,"
      assert email.text_body =~ "/atasan/lembur"
      assert email.text_body =~ "jangan balas email ini"
      refute email.text_body =~ "Rp"

      delivery = Repo.get!(Delivery, delivery.id)
      assert delivery.status == "terkirim"
      assert delivery.attempts == 1
      assert delivery.sent_at
    end

    test "mailer Logger: delivery tertunda_prasyarat, tidak diklaim terkirim, in-app tetap" do
      put_mailer_adapter(Swoosh.Adapters.Logger)
      refute Notifications.mailer_configured?()

      user = user_with_role_fixture("karyawan")
      delivery = notify_one(user)

      assert :ok = perform_job(EmailDelivery, %{"delivery_id" => delivery.id})
      refute_received {:email, _}

      delivery = Repo.get!(Delivery, delivery.id)
      assert delivery.status == "tertunda_prasyarat"
      assert delivery.attempts == 0
      assert delivery.sent_at == nil
      assert delivery.last_error =~ "Mailer belum terkonfigurasi"
      assert length(notifications_for(user.id)) == 1
    end

    test "galat provider: retry, lalu gagal sesudah percobaan ke-5" do
      put_mailer_adapter(FailingAdapter)
      user = user_with_role_fixture("karyawan")
      delivery = notify_one(user)

      assert {:error, _} =
               EmailDelivery.perform(%Oban.Job{
                 args: %{"delivery_id" => delivery.id},
                 attempt: 1
               })

      delivery = Repo.get!(Delivery, delivery.id)
      assert delivery.status == "menunggu"
      assert delivery.attempts == 1
      assert delivery.last_error =~ "provider menolak"

      assert {:error, _} =
               EmailDelivery.perform(%Oban.Job{
                 args: %{"delivery_id" => delivery.id},
                 attempt: 5
               })

      delivery = Repo.get!(Delivery, delivery.id)
      assert delivery.status == "gagal"
      assert delivery.attempts == 2
    end

    test "penerima berubah nonaktif sebelum job jalan: dilewati_tanpa_akun" do
      user = user_with_role_fixture("karyawan")
      delivery = notify_one(user)
      {:ok, _} = user |> Ecto.Changeset.change(%{status: "nonaktif"}) |> Repo.update()

      assert :ok = perform_job(EmailDelivery, %{"delivery_id" => delivery.id})
      assert Repo.get!(Delivery, delivery.id).status == "dilewati_tanpa_akun"
      refute_received {:email, _}
    end

    test "job unik per delivery: enqueue ganda tidak membuat job kedua" do
      user = user_with_role_fixture("karyawan")
      delivery = notify_one(user)

      assert {:ok, _job} = delivery.id |> EmailDelivery.new_job() |> Oban.insert()
      assert Repo.aggregate(Oban.Job, :count) == 1
    end

    test "MAIL_FROM dipakai email notifikasi + UserNotifier" do
      previous = Application.get_env(:hris, :mail_from)
      Application.put_env(:hris, :mail_from, "HRIS Perusahaan <no-reply@perusahaan.example>")
      on_exit(fn -> Application.put_env(:hris, :mail_from, previous) end)

      assert Hris.Mailer.from_address() == {"HRIS Perusahaan", "no-reply@perusahaan.example"}

      user = user_with_role_fixture("karyawan")
      delivery = notify_one(user)
      assert :ok = perform_job(EmailDelivery, %{"delivery_id" => delivery.id})
      assert_received {:email, email}
      assert email.from == {"HRIS Perusahaan", "no-reply@perusahaan.example"}
    end
  end

  describe "UAT-18 kontrak + probation (P3/P7)" do
    test "contract_until 30 hari lagi: HR + atasan tepat satu, jalan lagi tidak ganda" do
      %{hr_user: hr_user} = hr_user_and_employee()
      supervisor_user = user_with_role_fixture("atasan")
      supervisor = employee_fixture(%{name: "Atasan Kontrak", user_id: supervisor_user.id})

      employee =
        employee_fixture(%{
          name: "Karyawan Kontrak",
          status: "kontrak",
          contract_until: ~D[2027-01-20],
          supervisor_id: supervisor.id
        })

      assert {:ok, result} = perform_job(Reminders, %{"today" => "2026-12-21"})
      assert result["contract"]["created"] == 2

      assert [hr_notification] = notifications_for(hr_user.id)
      assert hr_notification.event_type == "contract_expiring"
      assert hr_notification.path == "/hr/karyawan/#{employee.id}"
      assert hr_notification.body =~ "Karyawan Kontrak"
      assert hr_notification.body =~ "30 hari lagi"

      assert [supervisor_notification] = notifications_for(supervisor_user.id)
      assert supervisor_notification.path == "/notifikasi"

      # Besok jalan lagi: dedupe per tanggal kontrak, tidak ganda.
      assert {:ok, result} = perform_job(Reminders, %{"today" => "2026-12-22"})
      assert result["contract"]["created"] == 0
      assert length(notifications_for(hr_user.id)) == 1
    end

    test "kontrak diperpanjang: tanggal lama berhenti, tanggal baru diingatkan pada waktunya" do
      %{hr_user: hr_user} = hr_user_and_employee()

      employee =
        employee_fixture(%{
          name: "Karyawan Perpanjang",
          status: "kontrak",
          contract_until: ~D[2027-01-20]
        })

      assert {:ok, _} = perform_job(Reminders, %{"today" => "2026-12-21"})
      assert length(notifications_for(hr_user.id)) == 1

      {:ok, _} =
        employee
        |> Hris.Employees.Employee.changeset(%{contract_until: ~D[2028-01-20]})
        |> Repo.update()

      # Tanggal baru masih jauh: tidak ada pengingat baru.
      assert {:ok, result} = perform_job(Reminders, %{"today" => "2026-12-22"})
      assert result["contract"]["created"] == 0

      # Masuk rentang 30 hari tanggal baru: pengingat baru.
      assert {:ok, result} = perform_job(Reminders, %{"today" => "2027-12-25"})
      assert result["contract"]["created"] >= 1
      assert length(notifications_for(hr_user.id)) == 2
    end

    test "probation_until dalam 30 hari: HR + atasan (P7)" do
      %{hr_user: hr_user} = hr_user_and_employee()
      supervisor_user = user_with_role_fixture("atasan")
      supervisor = employee_fixture(%{name: "Atasan Probation", user_id: supervisor_user.id})

      employee_fixture(%{
        name: "Calon Tetap",
        status: "tetap",
        probation_until: ~D[2027-01-10],
        supervisor_id: supervisor.id
      })

      assert {:ok, result} = perform_job(Reminders, %{"today" => "2026-12-21"})
      assert result["probation"]["created"] == 2
      assert hd(notifications_for(hr_user.id)).event_type == "probation_expiring"
      assert hd(notifications_for(supervisor_user.id)).path == "/notifikasi"
    end

    test "di luar rentang 30 hari tidak diingatkan" do
      %{hr_user: _hr_user} = hr_user_and_employee()

      employee_fixture(%{
        name: "Kontrak Jauh",
        status: "kontrak",
        contract_until: ~D[2027-06-01]
      })

      assert {:ok, result} = perform_job(Reminders, %{"today" => "2026-12-21"})
      assert result["contract"]["created"] == 0
    end
  end

  describe "UAT-21 carryover (P5)" do
    test "jarak 30/7 hari: karyawan + ringkasan HR; saldo nol tidak dikirimi; tanpa baris saldo baru" do
      %{hr_user: hr_user} = hr_user_and_employee()
      owner_user = user_with_role_fixture("karyawan")
      owner = employee_fixture(%{name: "Pemilik Bawaan", user_id: owner_user.id})

      balance_fixture(owner, %{
        year: 2027,
        carryover_days: 5,
        carryover_used_days: 2,
        carryover_expires_on: ~D[2027-06-30]
      })

      zero_user = user_with_role_fixture("karyawan")
      zero = employee_fixture(%{name: "Saldo Nol", user_id: zero_user.id})

      balance_fixture(zero, %{
        year: 2027,
        carryover_days: 3,
        carryover_used_days: 3,
        carryover_expires_on: ~D[2027-06-30]
      })

      no_balance = employee_fixture(%{name: "Tanpa Baris Saldo"})
      balances_before = Repo.aggregate(Hris.Leave.Balance, :count)

      # 31 Mei 2027 = 30 hari sebelum 30 Juni 2027.
      assert {:ok, result} = perform_job(Reminders, %{"today" => "2027-05-31"})
      assert result["carryover"]["created"] == 2

      assert [owner_notification] = notifications_for(owner_user.id)
      assert owner_notification.event_type == "carryover_expiring"
      assert owner_notification.body =~ "3 hari"
      assert owner_notification.path == "/cuti-saya"
      assert notifications_for(zero_user.id) == []

      assert [summary] = notifications_for(hr_user.id)
      assert summary.event_type == "carryover_expiring_summary"
      assert summary.body =~ "1 karyawan"
      assert summary.body =~ "total 3 hari"

      # Query baca-saja: tidak membuat baris saldo untuk siapa pun.
      assert Repo.aggregate(Hris.Leave.Balance, :count) == balances_before
      _ = no_balance

      # Jalan lagi hari yang sama: tidak ganda. Jarak 7 hari: kabar baru.
      assert {:ok, result} = perform_job(Reminders, %{"today" => "2027-05-31"})
      assert result["carryover"]["created"] == 0

      assert {:ok, result} = perform_job(Reminders, %{"today" => "2027-06-23"})
      assert result["carryover"]["created"] == 2
      assert length(notifications_for(owner_user.id)) == 2
    end
  end

  describe "Harian 21 (P6)" do
    test "sekali per tingkat per bulan; naik tingkat berkabar lagi" do
      %{hr_user: hr_user} = hr_user_and_employee()

      daily =
        employee_fixture(%{name: "Harian Uji", status: "harian", hire_date: ~D[2026-11-01]})

      attendance_days_fixture(daily, month_days(2026, 12, 17))

      assert {:ok, result} = perform_job(Reminders, %{"today" => "2026-12-21"})
      assert result["daily21"]["created"] == 1
      assert [notification] = notifications_for(hr_user.id)
      assert notification.event_type == "daily21_alert"
      assert notification.path == "/hr/harian-21"
      assert notification.body =~ "17 hari"

      assert {:ok, result} = perform_job(Reminders, %{"today" => "2026-12-22"})
      assert result["daily21"]["created"] == 0

      # Naik ke melewati batas (>= 21 hari bulan ini): kabar baru.
      attendance_days_fixture(daily, Enum.map(18..21, &Date.new!(2026, 12, &1)))
      assert {:ok, result} = perform_job(Reminders, %{"today" => "2026-12-23"})
      assert result["daily21"]["created"] == 1
      assert length(notifications_for(hr_user.id)) == 2
    end
  end

  describe "pengingat antrean §7.5" do
    test "menunggu >2 hari maks 3 kali, berhenti sesudah diputuskan" do
      %{supervisor: supervisor, supervisor_user: supervisor_user, employee: employee} =
        supervisor_and_employee()

      {:ok, request} = Overtime.create_request(employee, valid_overtime_attributes())
      assert length(notifications_for(supervisor_user.id)) == 1

      backdate = fn days ->
        inserted = DateTime.add(DateTime.utc_now(:second), -days * 86_400 - 3_600, :second)

        Repo.update_all(
          from(r in Overtime.Request, where: r.id == ^request.id),
          set: [inserted_at: inserted]
        )
      end

      now = DateTime.utc_now(:second) |> DateTime.to_iso8601()
      today = Hris.Attendance.jakarta_today() |> Date.to_iso8601()

      # Umur 1 hari: belum pengingat.
      backdate.(1)
      assert {:ok, result} = perform_job(Reminders, %{"today" => today, "now" => now})
      assert result["queue"]["created"] == 0

      # Umur >2 hari: pengingat ke-1; jalan lagi tidak ganda.
      backdate.(3)
      assert {:ok, result} = perform_job(Reminders, %{"today" => today, "now" => now})
      assert result["queue"]["created"] == 1
      assert {:ok, result} = perform_job(Reminders, %{"today" => today, "now" => now})
      assert result["queue"]["created"] == 0

      # Umur >4 dan >6 hari: ke-2 dan ke-3.
      backdate.(5)
      assert {:ok, result} = perform_job(Reminders, %{"today" => today, "now" => now})
      assert result["queue"]["created"] == 1
      backdate.(7)
      assert {:ok, result} = perform_job(Reminders, %{"today" => today, "now" => now})
      assert result["queue"]["created"] == 1

      reminders =
        Enum.filter(notifications_for(supervisor_user.id), &(&1.event_type == "queue_reminder"))

      assert length(reminders) == 3
      assert hd(reminders).title =~ "Pengingat:"

      # Sesudah diputuskan atasan, pengingat tahap atasan berhenti.
      request = Repo.get!(Overtime.Request, request.id)
      {:ok, _} = Overtime.reject_supervisor(request, supervisor, supervisor_user, "Selesai")
      backdate.(9)
      assert {:ok, result} = perform_job(Reminders, %{"today" => today, "now" => now})
      assert result["queue"]["created"] == 0
    end
  end

  describe "email tertunda + retensi §7.6" do
    test "tertunda <7 hari dijadwalkan ulang saat mailer aktif; yang tua tidak" do
      put_mailer_adapter(Swoosh.Adapters.Logger)
      user = user_with_role_fixture("karyawan")
      delivery = notify_one(user)
      assert :ok = perform_job(EmailDelivery, %{"delivery_id" => delivery.id})
      assert Repo.get!(Delivery, delivery.id).status == "tertunda_prasyarat"

      # Mailer kini aktif (adapter Test bawaan test).
      Application.put_env(:hris, Hris.Mailer, adapter: Swoosh.Adapters.Test)
      today = Hris.Attendance.jakarta_today() |> Date.to_iso8601()
      now = DateTime.utc_now(:second) |> DateTime.to_iso8601()

      assert {:ok, result} = perform_job(Reminders, %{"today" => today, "now" => now})
      assert result["email_rescheduled"] == 1
      assert Repo.get!(Delivery, delivery.id).status == "menunggu"

      # Delivery tertunda berumur > 7 hari tidak dikirim basi.
      old_user = user_with_role_fixture("karyawan")
      old_delivery = notify_one(old_user, %{dedupe_key: "overtime_pending_supervisor:2"})

      Repo.update_all(
        from(d in Delivery, where: d.id == ^old_delivery.id),
        set: [
          status: "tertunda_prasyarat",
          inserted_at: DateTime.add(DateTime.utc_now(:second), -8 * 86_400, :second)
        ]
      )

      assert {:ok, result} = perform_job(Reminders, %{"today" => today, "now" => now})
      assert result["email_rescheduled"] == 0
      assert Repo.get!(Delivery, old_delivery.id).status == "tertunda_prasyarat"
    end

    test "retensi tanggal 1: hanya sudah dibaca >12 bulan yang dihapus" do
      user = user_with_role_fixture("karyawan")

      {:ok, _} = Notifications.notify([user.id], attrs(%{dedupe_key: "retensi:lama-dibaca"}))
      {:ok, _} = Notifications.notify([user.id], attrs(%{dedupe_key: "retensi:lama-belum"}))
      {:ok, _} = Notifications.notify([user.id], attrs(%{dedupe_key: "retensi:baru-dibaca"}))

      old = ~U[2025-11-01 00:00:00Z]
      now = ~U[2026-12-01 01:00:00Z]

      Repo.update_all(
        from(n in Notification, where: n.dedupe_key == "retensi:lama-dibaca"),
        set: [inserted_at: old, read_at: old]
      )

      Repo.update_all(
        from(n in Notification, where: n.dedupe_key == "retensi:lama-belum"),
        set: [inserted_at: old]
      )

      Repo.update_all(
        from(n in Notification, where: n.dedupe_key == "retensi:baru-dibaca"),
        set: [read_at: now]
      )

      # Bukan tanggal 1: tidak menghapus.
      assert {:ok, result} =
               perform_job(Reminders, %{
                 "today" => "2026-12-02",
                 "now" => DateTime.to_iso8601(now)
               })

      assert result["retention_deleted"] == 0

      assert {:ok, result} =
               perform_job(Reminders, %{
                 "today" => "2026-12-01",
                 "now" => DateTime.to_iso8601(now)
               })

      assert result["retention_deleted"] == 1
      keys = Enum.map(notifications_for(user.id), & &1.dedupe_key)
      assert "retensi:lama-belum" in keys
      assert "retensi:baru-dibaca" in keys
      refute "retensi:lama-dibaca" in keys
    end
  end

  describe "P2 cut-off payroll" do
    test "pemegang payroll.manage dikabari, dedupe per payday" do
      %{hr_user: hr_user} = hr_user_and_employee()

      assert {:ok, result} = perform_job(CutoffReminder, %{"today" => "2026-12-21"})
      assert result.notifications_created == 1

      assert [notification] = notifications_for(hr_user.id)
      assert notification.event_type == "payroll_cutoff"
      assert notification.category == "pengingat"
      assert notification.body =~ "25 Desember 2026"
      assert notification.path == "/hr/penggajian"

      assert {:ok, result} = perform_job(CutoffReminder, %{"today" => "2026-12-21"})
      assert result.notifications_created == 0
      assert result.notifications_skipped_duplicate == 1
    end
  end
end
