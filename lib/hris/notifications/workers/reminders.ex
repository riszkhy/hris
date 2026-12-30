defmodule Hris.Notifications.Workers.Reminders do
  @moduledoc """
  Pengingat terjadwal harian (FR-10 Sprint 12, spesifikasi §7):
  cron Oban tiap hari 08.00 Asia/Jakarta. Semua idempoten lewat
  dedupe key, jadi jalan dua kali sehari tidak menggandakan kabar.

  - Kontrak (P3, OI-20) + probation (P7): `contract_until`/
    `probation_until` dalam rentang hari ini..+30 hari -> HR (role
    `hr`/`system_admin`, tautan halaman karyawan) + atasan langsung
    terkini (tautan `/notifikasi`, tanpa halaman karyawan).
  - Dokumen kedaluwarsa (P4, FR-11 Sprint 13): dokumen berlaku
    karyawan aktif kedaluwarsa hari ini..+30 hari -> pemegang
    `documents.view` (tautan halaman dokumen karyawan), atasan
    langsung hanya kontrak/sertifikat (tautan `/atasan/dokumen`,
    OI-19), dan pemilik dokumen (tautan `/dokumen-saya`). Sekali
    per dokumen per tanggal kedaluwarsa (dedupe key).
  - Carryover (P5): jarak tepat 30 dan 7 hari sebelum hangus ->
    karyawan pemilik saldo > 0 + satu ringkasan HR per jarak.
    Query saldo baca-saja, tidak membuat baris saldo.
  - Harian 21 (P6): sekali per karyawan per bulan per tingkat ke
    pemegang `daily21.view`.
  - Antrean approval (§7.5, OI-17): menunggu > 2×24 jam, maks 3
    kali per pengajuan (>2, >4, >6 hari), berhenti saat diputuskan.
  - Appraisal (FR-13 Sprint 15): pengingat batas tahap H-7/H-1/
    lewat ke pihak yang belum mengisi (lewat juga appraisal.view),
    dedupe per peserta + tahap + jarak, tanpa nilai di email.
  - Onboarding (FR-15 Sprint 17): sinkron tugas otomatis dari data
    nyata (catat terpenuhi/selesai/buka kembali), pengingat tenggat
    H-1/hari-H/lewat bucket ke penanggung jawab, ringkasan mingguan
    lewat tenggat ke onboarding.manage tanpa nama di email.
  - Offboarding (FR-16 Sprint 18): sinkron tugas otomatis dari
    data nyata, pengingat tenggat H-1/hari-H/lewat bucket ke
    penanggung jawab (karyawan meninggal/tidak dikabari tidak
    menerima apa pun), ringkasan mingguan lewat tenggat ke
    offboarding.manage tanpa nama/jenis di email, akun belum
    dinonaktifkan ditandai.
  - Pelatihan (FR-14 Sprint 16): pengingat sesi H-3/H-1 ke peserta
    terdaftar (bukan daftar tunggu/batal) + ringkasan kepatuhan
    pelatihan wajib maks 1x/minggu/katalog ke training.view dan
    atasan, tanpa nama karyawan di email.
  - Tukar shift (FR-18 Sprint 20): kedaluwarsa belum tuntas
    melewati batas 12 jam sebelum shift, `disetujui` lewat
    tanggal menjadi `selesai`, pengingat H-1 ke kedua pihak
    (kategori `tukar_shift`, email tanpa alasan).
  - K3 (FR-19 Sprint 21): triase lewat 1x24 jam, investigasi
    lewat tenggat, CAPA H-3/H-1/lewat, lapor eksternal
    perlu_belum menua >3 hari (kategori `k3`, isi netral tanpa
    korban/pelapor).
  - Reimbursement (FR-24 Sprint 24): antrean klaim pola yang sama
    (>2x24 jam, maks 3x), kategori `reimbursement`, email tanpa
    nominal/keperluan.
  - Kasbon (FR-25 Sprint 24): antrean pemeriksaan/persetujuan/
    kesepakatan pola yang sama, kategori `kasbon`, hanya
    `loans.manage` (atasan tidak pernah), email tanpa
    nominal/alasan.
  - Email `tertunda_prasyarat` umur < 7 hari dijadwalkan ulang
    bila mailer kini terkonfigurasi.
  - Retensi tanggal 1: notifikasi sudah dibaca > 12 bulan dihapus;
    yang belum dibaca tidak pernah dihapus otomatis.

  Argumen opsional `today` (ISO date) dan `now` (ISO datetime UTC)
  pola worker yang ada, supaya bisa diuji tanpa menunggu jam.
  """
  use Oban.Worker, queue: :notifications, max_attempts: 3

  import Ecto.Query, warn: false
  require Logger

  alias Hris.Attendance
  alias Hris.Attendance.Correction
  alias Hris.Employees.Employee
  alias Hris.Leave.Balance
  alias Hris.Leave.Request, as: LeaveRequest
  alias Hris.Notifications
  alias Hris.Notifications.{Delivery, Events, Notification, Templates}
  alias Hris.Notifications.Workers.EmailDelivery
  alias Hris.Overtime
  alias Hris.Overtime.Request, as: OvertimeRequest
  alias Hris.Repo

  @hr_roles ["hr", "system_admin"]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    today =
      case args["today"] do
        nil -> Attendance.jakarta_today()
        iso -> Date.from_iso8601!(iso)
      end

    now =
      case args["now"] do
        nil ->
          today
          |> NaiveDateTime.new!(~T[08:00:00])
          |> Attendance.jakarta_to_utc()

        iso ->
          {:ok, datetime, _offset} = DateTime.from_iso8601(iso)
          datetime
      end

    result = %{
      "action" => "notification_reminders",
      "today" => Date.to_iso8601(today),
      "contract" => contract_reminders(today),
      "probation" => probation_reminders(today),
      "documents" => document_reminders(today),
      "carryover" => carryover_reminders(today),
      "daily21" => daily21_reminders(today),
      "queue" => queue_reminders(now),
      "email_rescheduled" => reschedule_pending_emails(now),
      "applicant_email_rescheduled" =>
        Hris.Recruitment.Workers.ApplicantEmail.reschedule_pending(now),
      "offers_expired" => Hris.Recruitment.expire_offers(today),
      "appraisal_deadlines" =>
        today |> Hris.Appraisal.send_deadline_reminders() |> stringify_counts(),
      "training_reminders" =>
        today |> Hris.Training.send_session_reminders() |> stringify_counts(),
      "training_compliance" =>
        today |> Hris.Training.send_compliance_summaries() |> stringify_counts(),
      "onboarding_sync" => today |> Hris.Onboarding.sync_auto_tasks() |> stringify_counts(),
      "onboarding_reminders" =>
        today |> Hris.Onboarding.send_task_reminders() |> stringify_counts(),
      "onboarding_overdue_summary" =>
        today |> Hris.Onboarding.send_overdue_summary() |> stringify_counts(),
      "offboarding_sync" => today |> Hris.Offboarding.sync_auto_tasks() |> stringify_counts(),
      "offboarding_reminders" =>
        today |> Hris.Offboarding.send_task_reminders() |> stringify_counts(),
      "offboarding_overdue_summary" =>
        today |> Hris.Offboarding.send_overdue_summary() |> stringify_counts(),
      "shift_swaps" => today |> Hris.ShiftSwaps.run_daily(now) |> stringify_counts(),
      "k3" => Hris.Safety.send_reminders(today, now) |> stringify_counts(),
      # Sprint 22 FR-20: kelengkapan pajak (§6.3) + ringkasan
      # mingguan koreksi menua sesudah pengingat ketiga (§7.3).
      "tax_completeness" =>
        today |> Hris.Payroll.send_tax_completeness_summary() |> stringify_counts(),
      "correction_weekly_summary" =>
        Attendance.send_weekly_correction_summary(today, now) |> stringify_counts(),
      # Sprint 23 FR-21: bukti menyusul >14 hari, H-7 melahirkan
      # mulai (HR), H-3 kembali bekerja cuti khusus panjang.
      "special_leave" => today |> Hris.Leave.send_special_reminders() |> stringify_counts(),
      # Sprint 23 FR-23: rekap BPJS belum terbayar H+3/H+7 payday
      # ke payroll.manage (pengingat relatif, bukan tenggat hukum).
      "bpjs_recap" => today |> Hris.Bpjs.send_reminders() |> stringify_counts(),
      # Sprint 23 FR-22: THR belum terbit H-30/H-14/H-7 hari raya
      # (tanggal diisi HR di run) ke payroll.manage + approve.
      "thr" => today |> Hris.Thr.send_reminders() |> stringify_counts(),
      "retention_deleted" => retention(today, now)
    }

    Logger.info("Pengingat notifikasi harian: #{inspect(result)}")
    {:ok, result}
  end

  ## Kontrak (P3) & probation (P7)

  defp contract_reminders(today) do
    until = Date.add(today, 30)

    employees =
      Repo.all(
        from e in Employee,
          where:
            e.active == true and e.status == "kontrak" and
              not is_nil(e.contract_until) and e.contract_until >= ^today and
              e.contract_until <= ^until,
          order_by: [asc: e.contract_until, asc: e.name],
          preload: [:department, :supervisor]
      )

    Enum.map(employees, fn employee ->
      days_left = Date.diff(employee.contract_until, today)

      body =
        "Kontrak #{employee.name} (#{employee.employee_code}" <>
          department_suffix(employee) <>
          ") berakhir #{Templates.format_date(employee.contract_until)} " <>
          "(#{days_left} hari lagi)."

      expiry_notify(employee, %{
        event_type: "contract_expiring",
        title: "Kontrak karyawan mau berakhir",
        body: body,
        dedupe_key: "contract_expiring:#{employee.id}:#{employee.contract_until}"
      })
    end)
    |> Notifications.merge_results()
    |> stringify_counts()
  end

  defp probation_reminders(today) do
    until = Date.add(today, 30)

    employees =
      Repo.all(
        from e in Employee,
          where:
            e.active == true and e.status == "tetap" and
              not is_nil(e.probation_until) and e.probation_until >= ^today and
              e.probation_until <= ^until,
          order_by: [asc: e.probation_until, asc: e.name],
          preload: [:department, :supervisor]
      )

    Enum.map(employees, fn employee ->
      days_left = Date.diff(employee.probation_until, today)

      body =
        "Masa probation #{employee.name} (#{employee.employee_code}" <>
          department_suffix(employee) <>
          ") berakhir #{Templates.format_date(employee.probation_until)} " <>
          "(#{days_left} hari lagi)."

      expiry_notify(employee, %{
        event_type: "probation_expiring",
        title: "Probation karyawan mau berakhir",
        body: body,
        dedupe_key: "probation_expiring:#{employee.id}:#{employee.probation_until}"
      })
    end)
    |> Notifications.merge_results()
    |> stringify_counts()
  end

  # HR tautan halaman karyawan; atasan tautan /notifikasi saja
  # (keputusan Riszkhy: tanpa halaman karyawan untuk atasan).
  defp expiry_notify(employee, attrs) do
    hr_result =
      Events.notify_role_holders(
        @hr_roles,
        Map.merge(attrs, %{
          category: "pengingat",
          path: "/hr/karyawan/#{employee.id}",
          entity_type: "employee",
          entity_id: employee.id
        })
      )

    supervisor_result =
      case Notifications.active_user_id_for_employee(employee.supervisor_id) do
        nil ->
          if employee.supervisor_id do
            %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 1}
          else
            %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
          end

        supervisor_user_id ->
          {:ok, result} =
            Notifications.notify(
              [supervisor_user_id],
              Map.merge(attrs, %{
                category: "pengingat",
                path: "/notifikasi",
                entity_type: "employee",
                entity_id: employee.id
              })
            )

          Map.put(result, :skipped_without_account, 0)
      end

    Notifications.merge_results([hr_result, supervisor_result])
  end

  defp department_suffix(%Employee{department: %{name: name}}), do: ", #{name}"
  defp department_suffix(_employee), do: ""

  ## Dokumen kedaluwarsa (P4, FR-11 Sprint 13)

  # Penerima disetujui Riszkhy 21 Des 2026: pemegang documents.view
  # + atasan langsung hanya kontrak/sertifikat (OI-19) + pemilik.
  # Tanpa akun aktif dilewati terhitung, pola langkah lain.
  defp document_reminders(today) do
    today
    |> Hris.Documents.expiring(30)
    |> Enum.flat_map(fn document ->
      employee = document.employee
      days_left = Date.diff(document.expires_on, today)

      hr_result =
        Events.notify_permission_holders(
          "documents.view",
          Templates.document_expiring(
            employee,
            document,
            days_left,
            "/hr/karyawan/#{employee.id}/dokumen"
          )
        )

      supervisor_result =
        if document.kind in Hris.Documents.supervisor_visible_kinds() do
          case Notifications.active_user_id_for_employee(employee.supervisor_id) do
            nil ->
              if employee.supervisor_id do
                %{
                  created: 0,
                  skipped_duplicate: 0,
                  skipped_inactive: 0,
                  skipped_without_account: 1
                }
              else
                %{
                  created: 0,
                  skipped_duplicate: 0,
                  skipped_inactive: 0,
                  skipped_without_account: 0
                }
              end

            supervisor_user_id ->
              {:ok, result} =
                Notifications.notify(
                  [supervisor_user_id],
                  Templates.document_expiring(employee, document, days_left, "/atasan/dokumen")
                )

              Map.put(result, :skipped_without_account, 0)
          end
        else
          %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
        end

      {:ok, owner_result} =
        Notifications.notify_employee(
          employee.id,
          Templates.document_expiring(employee, document, days_left, "/dokumen-saya")
        )

      [hr_result, supervisor_result, owner_result]
    end)
    |> Notifications.merge_results()
    |> stringify_counts()
  end

  ## Carryover (P5)

  defp carryover_reminders(today) do
    [30, 7]
    |> Enum.map(fn jarak ->
      expires_on = Date.add(today, jarak)

      rows =
        Repo.all(
          from b in Balance,
            join: e in Employee,
            on: e.id == b.employee_id,
            where:
              b.carryover_expires_on == ^expires_on and
                b.carryover_days - b.carryover_used_days > 0 and
                e.active == true and e.status != "harian",
            order_by: [asc: e.name],
            select: {b, e}
        )

      individual =
        Enum.map(rows, fn {balance, employee} ->
          remaining = Balance.carryover_remaining(balance)

          {:ok, result} =
            Notifications.notify_employee(employee.id, %{
              event_type: "carryover_expiring",
              category: "pengingat",
              title: "Sisa cuti bawaan mau hangus",
              body:
                "Sisa cuti bawaan Anda #{remaining} hari hangus sesudah " <>
                  "#{Templates.format_date(expires_on)}. Ajukan cuti sebelum tanggal itu " <>
                  "bila ingin memakainya.",
              path: "/cuti-saya",
              entity_type: "employee",
              entity_id: employee.id,
              dedupe_key: "carryover_expiring:#{employee.id}:#{balance.year}:#{jarak}"
            })

          result
        end)

      summary =
        if rows == [] do
          []
        else
          total_days =
            Enum.sum(Enum.map(rows, fn {balance, _} -> Balance.carryover_remaining(balance) end))

          year = expires_on.year

          [
            Events.notify_role_holders(@hr_roles, %{
              event_type: "carryover_expiring_summary",
              category: "pengingat",
              title: "Ringkasan cuti bawaan mau hangus",
              body:
                "#{length(rows)} karyawan punya total #{total_days} hari cuti bawaan " <>
                  "yang hangus sesudah #{Templates.format_date(expires_on)}.",
              path: "/hr/cuti",
              entity_type: nil,
              entity_id: nil,
              dedupe_key: "carryover_expiring_summary:#{year}:#{jarak}"
            })
          ]
        end

      Notifications.merge_results(individual ++ summary)
    end)
    |> Notifications.merge_results()
    |> stringify_counts()
  end

  ## Harian 21 hari (P6)

  defp daily21_reminders(today) do
    month = Calendar.strftime(today, "%Y-%m")

    today
    |> Overtime.daily_monitoring()
    |> Enum.reject(&(&1.level == :ok))
    |> Enum.map(fn row ->
      employee = row.employee
      level = Atom.to_string(row.level)

      Events.notify_permission_holders("daily21.view", %{
        event_type: "daily21_alert",
        category: "pengingat",
        title: "Harian 21 hari: #{Overtime.monitoring_level_label(row.level)}",
        body:
          "#{employee.name} (#{employee.employee_code}) hadir #{row.current_days} hari " <>
            "bulan ini dan #{row.previous_days} hari bulan lalu — " <>
            "#{String.downcase(Overtime.monitoring_level_label(row.level))}. " <>
            "Berdasarkan status Harian saat ini.",
        path: "/hr/harian-21",
        entity_type: "employee",
        entity_id: employee.id,
        dedupe_key: "daily21:#{employee.id}:#{month}:#{level}"
      })
    end)
    |> Notifications.merge_results()
    |> stringify_counts()
  end

  ## Pengingat antrean approval (§7.5)

  defp queue_reminders(now) do
    overtime =
      Repo.all(
        from r in OvertimeRequest,
          where: r.status in ["menunggu_atasan", "menunggu_hr"],
          order_by: [asc: r.inserted_at]
      )
      |> Enum.flat_map(fn request ->
        case reminder_sequence(stage_started_at(request), now) do
          nil ->
            []

          ke ->
            employee = Repo.get!(Employee, request.employee_id)
            days = waiting_days(stage_started_at(request), now)

            attrs = %{
              event_type: "queue_reminder",
              category: "approval",
              title: "Pengingat: pengajuan lembur menunggu persetujuan",
              body:
                "Pengajuan lembur #{employee.name} #{Templates.overtime_when(request)} " <>
                  "sudah menunggu #{days} hari di tahap #{stage_label(request.status)}.",
              path:
                if(request.status == "menunggu_atasan", do: "/atasan/lembur", else: "/hr/lembur"),
              entity_type: "overtime_request",
              entity_id: request.id,
              dedupe_key: "queue_reminder:overtime_request:#{request.id}:#{ke}"
            }

            notify_groups(Events.overtime_queue_groups(request), attrs)
        end
      end)

    leave =
      Repo.all(
        from r in LeaveRequest,
          where: r.status in ["menunggu_atasan", "menunggu_hr"],
          order_by: [asc: r.inserted_at]
      )
      |> Enum.flat_map(fn request ->
        case reminder_sequence(stage_started_at(request), now) do
          nil ->
            []

          ke ->
            employee = Repo.get!(Employee, request.employee_id)
            days = waiting_days(stage_started_at(request), now)

            attrs = %{
              event_type: "queue_reminder",
              category: Templates.leave_category(request) || "approval",
              title: "Pengingat: #{Templates.leave_notify_label(request)} menunggu persetujuan",
              body:
                "Pengajuan #{Templates.leave_when(request)} dari #{employee.name} " <>
                  "sudah menunggu #{days} hari di tahap #{stage_label(request.status)}.",
              path: if(request.status == "menunggu_atasan", do: "/atasan/cuti", else: "/hr/cuti"),
              entity_type: "leave_request",
              entity_id: request.id,
              dedupe_key: "queue_reminder:leave_request:#{request.id}:#{ke}"
            }

            notify_groups(Events.leave_queue_groups(request), attrs)
        end
      end)

    corrections =
      Repo.all(
        from c in Correction, where: c.status == "diajukan", order_by: [asc: c.inserted_at]
      )
      |> Enum.flat_map(fn correction ->
        case reminder_sequence(correction.inserted_at, now) do
          nil ->
            []

          ke ->
            employee = Repo.get!(Employee, correction.employee_id)
            days = waiting_days(correction.inserted_at, now)

            attrs = %{
              event_type: "queue_reminder",
              category: "approval",
              title: "Pengingat: koreksi absensi menunggu persetujuan",
              body:
                "Koreksi absensi #{employee.name} tanggal " <>
                  "#{Templates.format_date(correction.attendance_date)} sudah menunggu " <>
                  "#{days} hari.",
              path: "/hr/absensi",
              entity_type: "correction",
              entity_id: correction.id,
              dedupe_key: "queue_reminder:correction:#{correction.id}:#{ke}"
            }

            notify_groups(Events.correction_queue_groups(correction), attrs)
        end
      end)

    reimbursement =
      Repo.all(
        from c in Hris.Reimbursements.Claim,
          where: c.status in ["menunggu_atasan", "menunggu_hr"],
          order_by: [asc: c.inserted_at]
      )
      |> Enum.flat_map(fn claim ->
        case reminder_sequence(stage_started_at(claim), now) do
          nil ->
            []

          ke ->
            employee = Repo.get!(Employee, claim.employee_id)
            days = waiting_days(stage_started_at(claim), now)

            attrs = %{
              event_type: "queue_reminder",
              category: "reimbursement",
              title: "Pengingat: klaim reimbursement menunggu persetujuan",
              body:
                "Pengajuan klaim reimbursement #{claim.category_name} #{employee.name} " <>
                  "sudah menunggu #{days} hari di tahap #{stage_label(claim.status)}.",
              email_body:
                "Ada klaim reimbursement menunggu persetujuan di HRIS. " <>
                  "Buka panel reimbursement untuk melihat rinciannya.",
              path:
                if(claim.status == "menunggu_atasan",
                  do: "/atasan/klaim",
                  else: "/hr/reimbursement"
                ),
              entity_type: "reimbursement_claim",
              entity_id: claim.id,
              dedupe_key: "queue_reminder:reimbursement_claim:#{claim.id}:#{ke}"
            }

            notify_groups(Events.reimbursement_queue_groups(claim), attrs)
        end
      end)

    kasbon =
      Repo.all(
        from l in Hris.Loans.Loan,
          where:
            l.status in ["menunggu_pemeriksaan", "menunggu_persetujuan", "menunggu_kesepakatan"],
          order_by: [asc: l.inserted_at]
      )
      |> Enum.flat_map(fn loan ->
        stage_at =
          case loan.status do
            "menunggu_persetujuan" -> loan.reviewed_at || loan.inserted_at
            "menunggu_kesepakatan" -> loan.approved_at || loan.inserted_at
            _other -> loan.inserted_at
          end

        case reminder_sequence(stage_at, now) do
          nil ->
            []

          ke ->
            employee = Repo.get!(Employee, loan.employee_id)
            days = waiting_days(stage_at, now)

            attrs = %{
              event_type: "queue_reminder",
              category: "kasbon",
              title: "Pengingat: kasbon menunggu proses",
              body:
                "Pengajuan kasbon #{employee.name} sudah menunggu #{days} hari " <>
                  "di tahap #{Hris.Loans.Loan.status_label(loan.status)}.",
              email_body:
                "Ada kasbon menunggu proses di HRIS. " <>
                  "Buka panel kasbon untuk melihat rinciannya.",
              path: "/hr/kasbon",
              entity_type: "employee_loan",
              entity_id: loan.id,
              dedupe_key: "queue_reminder:employee_loan:#{loan.id}:#{loan.status}:#{ke}"
            }

            notify_groups(Events.loan_queue_groups(loan), attrs)
        end
      end)

    (overtime ++ leave ++ corrections ++ reimbursement ++ kasbon)
    |> Notifications.merge_results()
    |> stringify_counts()
  end

  defp notify_groups(groups, attrs) do
    Enum.map(groups, fn {ids, _variant} ->
      {:ok, result} = Notifications.notify(ids, attrs)
      Map.put(result, :skipped_without_account, 0)
    end)
  end

  defp stage_started_at(%{status: "menunggu_hr", supervisor_decided_at: %DateTime{} = at}), do: at
  defp stage_started_at(%{inserted_at: inserted_at}), do: inserted_at

  defp stage_label("menunggu_atasan"), do: "atasan"
  defp stage_label("menunggu_hr"), do: "HR"
  defp stage_label(_other), do: "persetujuan"

  # Urutan pengingat 1..3 pada umur >2, >4, >6 hari; nil bila <= 2 hari.
  defp reminder_sequence(%DateTime{} = started_at, %DateTime{} = now) do
    age_seconds = DateTime.diff(now, started_at, :second)

    if age_seconds > 2 * 86_400 do
      min(3, div(age_seconds - 1, 2 * 86_400))
    end
  end

  defp waiting_days(started_at, now) do
    div(DateTime.diff(now, started_at, :second), 86_400)
  end

  ## Email tertunda + retensi (§7.6)

  defp reschedule_pending_emails(now) do
    if Notifications.mailer_configured?() do
      cutoff = DateTime.add(now, -7 * 86_400, :second)

      deliveries =
        Repo.all(
          from d in Delivery,
            where: d.status == "tertunda_prasyarat" and d.inserted_at > ^cutoff,
            order_by: [asc: d.inserted_at]
        )

      Enum.count(deliveries, fn delivery ->
        {:ok, _} =
          delivery
          |> Delivery.changeset(%{status: "menunggu", last_error: nil})
          |> Repo.update()

        {:ok, _job} = delivery.id |> EmailDelivery.new_job() |> Oban.insert()
        true
      end)
    else
      0
    end
  end

  defp retention(%Date{day: 1} = today, now) do
    cutoff_date = one_year_before(today)
    cutoff = DateTime.new!(cutoff_date, ~T[00:00:00], "Etc/UTC")
    _ = now

    {count, _} =
      Repo.delete_all(
        from n in Notification,
          where: not is_nil(n.read_at) and n.inserted_at < ^cutoff
      )

    count
  end

  defp retention(_today, _now), do: 0

  defp one_year_before(%Date{year: year, month: month, day: day}) do
    day = min(day, Date.days_in_month(Date.new!(year - 1, month, 1)))
    Date.new!(year - 1, month, day)
  end

  defp stringify_counts(counts) do
    Map.new(counts, fn {key, value} -> {Atom.to_string(key), value} end)
  end
end
