defmodule Hris.Notifications.Events do
  @moduledoc """
  Pemetaan peristiwa bisnis -> penerima + judul/isi/tautan/dedupe
  (FR-10 Sprint 12, spesifikasi §3). Dipanggil konteks bisnis di
  dalam `Hris.Notifications.transact/1` yang sama dengan perubahan
  bisnisnya; worker pengingat memakai ulang resolusi penerima
  antrean yang sama (§7.5).

  Aturan penerima: hanya akun aktif; pelaku + pemohon dilewati untuk
  kabar antrean; atasan snapshot tanpa akun aktif -> kabar dialihkan
  ke pemegang permission tahap HR dengan penanda; tanpa atasan ->
  pemegang permission tahap HR berpenanda "Tanpa atasan".
  """

  import Ecto.Query, warn: false

  alias Hris.Authorization
  alias Hris.Employees.Employee
  alias Hris.Notifications
  alias Hris.Notifications.Templates
  alias Hris.Repo

  ## Lembur (L1–L6)

  def overtime_created(request) do
    employee = employee!(request.employee_id)
    when_text = Templates.overtime_when(request)

    queue_notify(request, "overtime.approve_hr", %{
      supervisor: %{
        event_type: "overtime_pending_supervisor",
        category: "approval",
        title: "Pengajuan lembur menunggu persetujuan",
        body: "Pengajuan lembur #{employee.name} #{when_text} menunggu persetujuan Anda.",
        path: "/atasan/lembur",
        entity_type: "overtime_request",
        entity_id: request.id,
        dedupe_key: "overtime_pending_supervisor:#{request.id}"
      },
      hr_no_supervisor: %{
        event_type: "overtime_pending_hr",
        category: "approval",
        title: "Pengajuan lembur menunggu persetujuan HR",
        body:
          "Tanpa atasan: pengajuan lembur #{employee.name} #{when_text} " <>
            "menunggu persetujuan HR.",
        path: "/hr/lembur",
        entity_type: "overtime_request",
        entity_id: request.id,
        dedupe_key: "overtime_pending_hr:#{request.id}"
      },
      hr_diverted: fn supervisor_name ->
        %{
          event_type: "overtime_pending_hr",
          category: "approval",
          title: "Pengajuan lembur menunggu tahap atasan",
          body:
            "Atasan #{supervisor_name} belum punya akun aktif; pengajuan lembur " <>
              "#{employee.name} #{when_text} menunggu tahap atasan.",
          path: "/hr/lembur",
          entity_type: "overtime_request",
          entity_id: request.id,
          dedupe_key: "overtime_pending_hr:#{request.id}"
        }
      end
    })
  end

  def overtime_supervisor_approved(request, actor_user_id) do
    employee = employee!(request.employee_id)
    when_text = Templates.overtime_when(request)

    hr_result =
      notify_permission_holders(
        "overtime.approve_hr",
        %{
          event_type: "overtime_pending_hr",
          category: "approval",
          title: "Pengajuan lembur menunggu persetujuan HR",
          body:
            "Pengajuan lembur #{employee.name} #{when_text} disetujui atasan " <>
              "dan menunggu persetujuan HR.",
          path: "/hr/lembur",
          entity_type: "overtime_request",
          entity_id: request.id,
          dedupe_key: "overtime_pending_hr:#{request.id}"
        },
        exclude_user_ids: [actor_user_id, employee.user_id]
      )

    {:ok, applicant_result} =
      Notifications.notify_employee(
        employee.id,
        %{
          event_type: "overtime_approved_supervisor",
          category: "keputusan",
          title: "Pengajuan lembur disetujui atasan",
          body: "Pengajuan lembur Anda #{when_text} disetujui atasan, menunggu persetujuan HR.",
          path: "/lembur-saya",
          entity_type: "overtime_request",
          entity_id: request.id,
          dedupe_key: "overtime_approved_supervisor:#{request.id}"
        },
        exclude_user_ids: [actor_user_id]
      )

    Notifications.merge_results([hr_result, applicant_result])
  end

  def overtime_supervisor_rejected(request, actor_user_id) do
    employee = employee!(request.employee_id)

    applicant_decision(employee, actor_user_id, %{
      event_type: "overtime_rejected_supervisor",
      category: "keputusan",
      title: "Pengajuan lembur ditolak atasan",
      body:
        "Pengajuan lembur Anda #{Templates.overtime_when(request)} ditolak atasan. " <>
          "Alasan: #{request.rejection_reason}",
      path: "/lembur-saya",
      entity_type: "overtime_request",
      entity_id: request.id,
      dedupe_key: "overtime_rejected_supervisor:#{request.id}"
    })
  end

  def overtime_hr_approved(request, actor_user_id) do
    employee = employee!(request.employee_id)

    applicant_decision(employee, actor_user_id, %{
      event_type: "overtime_approved_hr",
      category: "keputusan",
      title: "Pengajuan lembur disetujui",
      body: "Pengajuan lembur Anda #{Templates.overtime_when(request)} disetujui HR.",
      path: "/lembur-saya",
      entity_type: "overtime_request",
      entity_id: request.id,
      dedupe_key: "overtime_approved_hr:#{request.id}"
    })
  end

  def overtime_hr_rejected(request, actor_user_id) do
    employee = employee!(request.employee_id)

    applicant_decision(employee, actor_user_id, %{
      event_type: "overtime_rejected_hr",
      category: "keputusan",
      title: "Pengajuan lembur ditolak HR",
      body:
        "Pengajuan lembur Anda #{Templates.overtime_when(request)} ditolak HR. " <>
          "Alasan: #{request.rejection_reason}",
      path: "/lembur-saya",
      entity_type: "overtime_request",
      entity_id: request.id,
      dedupe_key: "overtime_rejected_hr:#{request.id}"
    })
  end

  ## Cuti & izin (C1–C9)

  def leave_created(request) do
    employee = employee!(request.employee_id)
    label = Templates.leave_notify_label(request)
    when_text = Templates.leave_when(request)
    sudden? = request.leave_type == "izin_mendadak"

    queue_notify(request, "leave.approve_hr", %{
      supervisor: %{
        event_type: "leave_pending_supervisor",
        category: leave_category(request, "approval"),
        title: "#{label} menunggu persetujuan",
        body:
          if(sudden?,
            do: "Izin mendadak #{employee.name} #{when_text} menunggu keputusan Anda.",
            else: "Pengajuan #{when_text} dari #{employee.name} menunggu persetujuan Anda."
          ),
        path: "/atasan/cuti",
        entity_type: "leave_request",
        entity_id: request.id,
        dedupe_key: "leave_pending_supervisor:#{request.id}"
      },
      hr_no_supervisor: %{
        event_type: "leave_pending_hr",
        category: leave_category(request, "approval"),
        title: "#{label} menunggu persetujuan HR",
        body:
          "Tanpa atasan: pengajuan #{when_text} dari #{employee.name} menunggu persetujuan HR.",
        path: "/hr/cuti",
        entity_type: "leave_request",
        entity_id: request.id,
        dedupe_key: "leave_pending_hr:#{request.id}"
      },
      hr_diverted: fn supervisor_name ->
        %{
          event_type: "leave_pending_hr",
          category: leave_category(request, "approval"),
          title: "#{label} menunggu tahap atasan",
          body:
            "Atasan #{supervisor_name} belum punya akun aktif; pengajuan #{when_text} " <>
              "dari #{employee.name} menunggu tahap atasan.",
          path: "/hr/cuti",
          entity_type: "leave_request",
          entity_id: request.id,
          dedupe_key: "leave_pending_hr:#{request.id}"
        }
      end
    })
  end

  def leave_supervisor_approved(request, actor_user_id) do
    employee = employee!(request.employee_id)
    when_text = Templates.leave_when(request)

    if supervisor_final?(request) do
      # C6 + FR-21: izin mendadak / cuti khusus jalur atasan_saja
      # (berduka, pendampingan) final di atasan. HR tidak dikabari
      # sebagai antrean; HR tetap melihat di riwayat/panel.
      applicant_decision(employee, actor_user_id, %{
        event_type: "leave_approved_supervisor",
        category: leave_category(request, "keputusan"),
        title: "#{Templates.leave_notify_label(request)} disetujui",
        body: "Pengajuan #{when_text} Anda disetujui atasan.",
        path: "/cuti-saya",
        entity_type: "leave_request",
        entity_id: request.id,
        dedupe_key: "leave_approved_supervisor:#{request.id}"
      })
    else
      # C5: lanjut tahap HR + kabar kemajuan ke pemohon.
      hr_result =
        notify_permission_holders(
          "leave.approve_hr",
          %{
            event_type: "leave_pending_hr",
            category: leave_category(request, "approval"),
            title: "#{Templates.leave_notify_label(request)} menunggu persetujuan HR",
            body:
              "Pengajuan #{when_text} dari #{employee.name} disetujui atasan " <>
                "dan menunggu persetujuan HR.",
            path: "/hr/cuti",
            entity_type: "leave_request",
            entity_id: request.id,
            dedupe_key: "leave_pending_hr:#{request.id}"
          },
          exclude_user_ids: [actor_user_id, employee.user_id]
        )

      {:ok, applicant_result} =
        Notifications.notify_employee(
          employee.id,
          %{
            event_type: "leave_approved_supervisor",
            category: leave_category(request, "keputusan"),
            title: "#{Templates.leave_notify_label(request)} disetujui atasan",
            body: "Pengajuan #{when_text} Anda disetujui atasan, menunggu persetujuan HR.",
            path: "/cuti-saya",
            entity_type: "leave_request",
            entity_id: request.id,
            dedupe_key: "leave_approved_supervisor:#{request.id}"
          },
          exclude_user_ids: [actor_user_id]
        )

      Notifications.merge_results([hr_result, applicant_result])
    end
  end

  def leave_supervisor_rejected(request, actor_user_id) do
    employee = employee!(request.employee_id)

    applicant_decision(employee, actor_user_id, %{
      event_type: "leave_rejected_supervisor",
      category: leave_category(request, "keputusan"),
      title: "#{Templates.leave_notify_label(request)} ditolak atasan",
      body:
        "Pengajuan #{Templates.leave_when(request)} Anda ditolak atasan. " <>
          "Alasan: #{request.rejection_reason}",
      path: "/cuti-saya",
      entity_type: "leave_request",
      entity_id: request.id,
      dedupe_key: "leave_rejected_supervisor:#{request.id}"
    })
  end

  def leave_hr_approved(request, actor_user_id) do
    employee = employee!(request.employee_id)

    applicant_decision(employee, actor_user_id, %{
      event_type: "leave_approved_hr",
      category: leave_category(request, "keputusan"),
      title: "#{Templates.leave_notify_label(request)} disetujui",
      body: "Pengajuan #{Templates.leave_when(request)} Anda disetujui HR.",
      path: "/cuti-saya",
      entity_type: "leave_request",
      entity_id: request.id,
      dedupe_key: "leave_approved_hr:#{request.id}"
    })
  end

  def leave_hr_rejected(request, actor_user_id) do
    employee = employee!(request.employee_id)

    applicant_decision(employee, actor_user_id, %{
      event_type: "leave_rejected_hr",
      category: leave_category(request, "keputusan"),
      title: "#{Templates.leave_notify_label(request)} ditolak HR",
      body:
        "Pengajuan #{Templates.leave_when(request)} Anda ditolak HR. " <>
          "Alasan: #{request.rejection_reason}",
      path: "/cuti-saya",
      entity_type: "leave_request",
      entity_id: request.id,
      dedupe_key: "leave_rejected_hr:#{request.id}"
    })
  end

  # FR-21 §6: kategori cuti_khusus untuk jenis khusus; jenis lama
  # tetap approval/keputusan supaya perilaku lama tidak berubah.
  defp leave_category(request, fallback) do
    Templates.leave_category(request) || fallback
  end

  @doc "Final di atasan: izin mendadak atau snapshot jalur atasan_saja (FR-21)."
  def supervisor_final?(request) do
    request.leave_type == "izin_mendadak" or
      get_in(request.config_snapshot || %{}, ["approval_flow"]) == "atasan_saja"
  end

  @doc "Pembatalan cuti khusus: kabar ke karyawan (bila HR membatalkan) atau HR (bila karyawan membatalkan)."
  def leave_cancelled(request, actor_user_id) do
    employee = employee!(request.employee_id)
    when_text = Templates.leave_when(request)

    if employee.user_id == actor_user_id do
      notify_permission_holders(
        "leave.approve_hr",
        %{
          event_type: "leave_cancelled",
          category: "cuti_khusus",
          title: "#{Templates.leave_notify_label(request)} dibatalkan karyawan",
          body: "Pengajuan #{when_text} dari #{employee.name} dibatalkan karyawan.",
          email_body:
            "Pengajuan cuti khusus tanggal #{Templates.format_leave_dates(request.start_date, request.end_date)} dibatalkan karyawan. Buka halaman Cuti untuk rincian.",
          path: "/hr/cuti",
          entity_type: "leave_request",
          entity_id: request.id,
          dedupe_key: "leave_cancelled:#{request.id}"
        },
        exclude_user_ids: [actor_user_id]
      )
    else
      applicant_decision(employee, actor_user_id, %{
        event_type: "leave_cancelled",
        category: "cuti_khusus",
        title: "#{Templates.leave_notify_label(request)} dibatalkan",
        body: "Pengajuan #{when_text} Anda dibatalkan HR. Alasan: #{request.cancellation_reason}",
        email_body:
          "Pengajuan cuti khusus tanggal #{Templates.format_leave_dates(request.start_date, request.end_date)} Anda dibatalkan HR. Buka Cuti Saya untuk rincian.",
        path: "/cuti-saya",
        entity_type: "leave_request",
        entity_id: request.id,
        dedupe_key: "leave_cancelled:#{request.id}"
      })
    end
  end

  @doc "HR mengubah tanggal mulai cuti khusus sebelum final: kabar ke karyawan, netral di email."
  def leave_dates_changed(request, actor_user_id) do
    employee = employee!(request.employee_id)

    applicant_decision(employee, actor_user_id, %{
      event_type: "leave_dates_changed",
      category: "cuti_khusus",
      title: "Tanggal #{Templates.leave_notify_label(request)} diubah HR",
      body:
        "Tanggal pengajuan Anda diubah menjadi #{Templates.format_leave_dates(request.start_date, request.end_date)}.",
      email_body:
        "Tanggal pengajuan cuti khusus Anda diubah HR menjadi #{Templates.format_leave_dates(request.start_date, request.end_date)}. Buka Cuti Saya untuk rincian.",
      path: "/cuti-saya",
      entity_type: "leave_request",
      entity_id: request.id,
      dedupe_key: "leave_dates_changed:#{request.id}:#{request.start_date}"
    })
  end

  ## Koreksi absensi (K1–K3)

  def correction_submitted(correction) do
    employee = employee!(correction.employee_id)

    notify_permission_holders(
      "attendance.correct",
      %{
        event_type: "correction_submitted",
        category: "approval",
        title: "Koreksi absensi menunggu persetujuan",
        body:
          "Koreksi absensi #{employee.name} tanggal " <>
            "#{Templates.format_date(correction.attendance_date)} menunggu persetujuan Anda.",
        path: "/hr/absensi",
        entity_type: "correction",
        entity_id: correction.id,
        dedupe_key: "correction_submitted:#{correction.id}"
      },
      exclude_user_ids: [employee.user_id]
    )
  end

  def correction_approved(correction, actor_user_id) do
    employee = employee!(correction.employee_id)

    applicant_decision(employee, actor_user_id, %{
      event_type: "correction_approved",
      category: "keputusan",
      title: "Koreksi absensi disetujui",
      body:
        "Koreksi absensi Anda tanggal #{Templates.format_date(correction.attendance_date)} " <>
          "disetujui HR.",
      path: "/absensi-saya",
      entity_type: "correction",
      entity_id: correction.id,
      dedupe_key: "correction_approved:#{correction.id}"
    })
  end

  def correction_rejected(correction, actor_user_id) do
    employee = employee!(correction.employee_id)

    applicant_decision(employee, actor_user_id, %{
      event_type: "correction_rejected",
      category: "keputusan",
      title: "Koreksi absensi ditolak",
      body:
        "Koreksi absensi Anda tanggal #{Templates.format_date(correction.attendance_date)} " <>
          "ditolak HR. Catatan: #{correction.review_note}",
      path: "/absensi-saya",
      entity_type: "correction",
      entity_id: correction.id,
      dedupe_key: "correction_rejected:#{correction.id}"
    })
  end

  ## Payroll (P1 slip terbit, P2 cut-off)

  @doc """
  P1: kabari setiap karyawan pemilik slip pada run yang diterbitkan.
  Tanpa nominal. Karyawan tanpa akun aktif dilewati terhitung.
  """
  def payslips_published(run, payslips) do
    period = Templates.format_date_range(run.period_start, run.period_end)

    attrs = %{
      event_type: "payslip_published",
      category: "keputusan",
      title: "Slip gaji periode #{period} sudah terbit",
      body:
        "Slip gaji periode #{Templates.format_date(run.period_start)} s.d. " <>
          "#{Templates.format_date(run.period_end)} sudah terbit. " <>
          "Buka Slip Gaji Saya untuk melihatnya.",
      path: "/slip-gaji-saya",
      entity_type: "payroll_run",
      entity_id: run.id,
      dedupe_key: "payslip_published:#{run.id}"
    }

    payslips
    |> Enum.map(fn payslip ->
      {:ok, result} = Notifications.notify_employee(payslip.employee_id, attrs)
      result
    end)
    |> Notifications.merge_results()
  end

  @doc """
  P2: pengingat cut-off ke pemegang `payroll.manage`, dedupe per
  tanggal gajian. Sprint 22 §4.2/§6.3: `opts[:extra_lines]`
  (tarif lembur kosong terdampak, kelengkapan pajak) ikut isi
  tanpa nominal; penerima tambahan `opts[:extra_permissions]`.
  """
  def payroll_cutoff(period, draft_paydays, opts \\ []) do
    draft_text =
      case draft_paydays do
        [] -> "Tidak ada run draf yang menunggu."
        _ -> "#{length(draft_paydays)} run draf menunggu generate/koreksi/terbit."
      end

    extra = Keyword.get(opts, :extra_lines, [])
    extra_text = if extra == [], do: "", else: " " <> Enum.join(extra, " ")

    attrs = %{
      event_type: "payroll_cutoff",
      category: "pengingat",
      title: "Pengingat cut-off payroll",
      body:
        "Jendela koreksi payroll dibuka: periode cut-off " <>
          "#{Templates.format_date(period.period_start)} s.d. " <>
          "#{Templates.format_date(period.period_end)}, gajian " <>
          "#{Templates.format_date(period.payday_date)}. #{draft_text}#{extra_text}",
      path: "/hr/penggajian",
      entity_type: "payroll_run",
      entity_id: nil,
      dedupe_key: "payroll_cutoff:#{period.payday_date}"
    }

    results =
      Enum.map(["payroll.manage" | Keyword.get(opts, :extra_permissions, [])], fn permission ->
        notify_permission_holders(permission, attrs)
      end)

    Notifications.merge_results(results)
  end

  ## Payroll maker-checker + tarif (Sprint 22 FR-20 §8, kategori payroll)
  # Email tidak pernah memuat nominal gaji/penyesuaian/tarif;
  # alasan penolakan hanya in-app.

  @doc "Run diajukan -> pemegang payroll.approve (bukan maker/pengaju)."
  def payroll_run_submitted(run, actor_user_id) do
    notify_permission_holders(
      "payroll.approve",
      %{
        event_type: "payroll_run_submitted",
        category: "payroll",
        title: "Payroll menunggu persetujuan Anda",
        body:
          "Periode payroll gajian #{Templates.format_date(run.payday_date)} " <>
            "diajukan untuk persetujuan. Periksa snapshot total + perbandingan " <>
            "periode lalu sebelum menyetujui.",
        email_body:
          "Ada periode payroll yang menunggu persetujuan Anda. " <>
            "Buka halaman Penggajian untuk memeriksanya.",
        path: "/hr/penggajian/#{run.id}",
        entity_type: "payroll_run",
        entity_id: run.id,
        dedupe_key: "payroll_run_submitted:#{run.id}:#{run.submitted_at}"
      },
      exclude_user_ids: [actor_user_id]
    )
  end

  @doc "Run disetujui -> maker + pemegang payroll.manage."
  def payroll_run_approved(run, actor_user_id) do
    payroll_decision_notify(run, actor_user_id, %{
      event_type: "payroll_run_approved",
      title: "Payroll disetujui pemeriksa",
      body:
        "Periode payroll gajian #{Templates.format_date(run.payday_date)} " <>
          "disetujui pemeriksa dan siap diterbitkan (penyetuju tidak menerbitkan).",
      dedupe_key: "payroll_run_approved:#{run.id}:#{run.approved_at}"
    })
  end

  @doc "Run ditolak -> maker + payroll.manage; alasan di in-app saja."
  def payroll_run_rejected(run, actor_user_id, reason) do
    payroll_decision_notify(run, actor_user_id, %{
      event_type: "payroll_run_rejected",
      title: "Payroll ditolak pemeriksa, kembali draf",
      body:
        "Periode payroll gajian #{Templates.format_date(run.payday_date)} " <>
          "ditolak pemeriksa dan kembali draf. Alasan: #{reason}",
      email_body:
        "Ada periode payroll yang ditolak pemeriksa dan kembali draf. " <>
          "Buka halaman Penggajian untuk melihat alasannya.",
      dedupe_key: "payroll_run_rejected:#{run.id}:#{System.unique_integer([:positive])}"
    })
  end

  defp payroll_decision_notify(run, actor_user_id, attrs) do
    attrs =
      Map.merge(
        %{
          category: "payroll",
          email_body:
            "Ada keputusan pemeriksa atas periode payroll. " <>
              "Buka halaman Penggajian untuk melihatnya.",
          path: "/hr/penggajian/#{run.id}",
          entity_type: "payroll_run",
          entity_id: run.id
        },
        attrs
      )

    maker_ids =
      [run.created_by_id, run.last_edited_by_id]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.reject(&(&1 == actor_user_id))

    {:ok, maker_result} = Notifications.notify(maker_ids, attrs)

    manage_result =
      notify_permission_holders("payroll.manage", attrs, exclude_user_ids: [actor_user_id])

    Notifications.merge_results([
      Map.put(maker_result, :skipped_without_account, 0),
      manage_result
    ])
  end

  @doc "Versi tarif lembur baru -> payroll.approve + payroll.manage, tanpa nominal."
  def payroll_rates_changed(config, actor_user_id) do
    attrs = %{
      event_type: "payroll_rates_changed",
      category: "payroll",
      title: "Tarif lembur versi baru",
      body:
        "Tarif lembur versi baru berlaku mulai " <>
          "#{Templates.format_date(config.effective_from)} (alasan: #{config.reason}). " <>
          "Periksa di layar Tarif Lembur sebelum run berikutnya.",
      email_body:
        "Tarif lembur versi baru ditambahkan. Buka layar Tarif Lembur " <>
          "di halaman Penggajian untuk memeriksanya.",
      path: "/hr/penggajian/tarif-lembur",
      entity_type: "overtime_rate_config",
      entity_id: config.id,
      dedupe_key: "payroll_rates_changed:#{config.id}"
    }

    results =
      Enum.map(["payroll.approve", "payroll.manage"], fn permission ->
        notify_permission_holders(permission, attrs, exclude_user_ids: [actor_user_id])
      end)

    Notifications.merge_results(results)
  end

  @doc """
  Pengingat rekap BPJS belum terbayar H+3/H+7 sesudah payday
  (FR-23 Sprint 23 §5.3) -> pemegang `payroll.manage`, kategori
  `payroll`, tanpa nominal. Pengingat relatif tanggal gajian,
  bukan klaim tenggat hukum setor BPJS.
  """
  def bpjs_recap_reminder(run, institution, offset) do
    label = Hris.Bpjs.Recap.institution_label(institution)

    notify_permission_holders("payroll.manage", %{
      event_type: "bpjs_recap_reminder",
      category: "payroll",
      title: "Rekap #{label} belum ditandai terbayar (H+#{offset})",
      body:
        "Rekap #{label} periode gajian #{Templates.format_date(run.payday_date)} " <>
          "belum ditandai terbayar (H+#{offset} sesudah tanggal gajian). " <>
          "Pengingat ini relatif terhadap tanggal gajian, bukan tenggat hukum. " <>
          "Buka Rekap BPJS untuk memeriksa dan menandai terbayar.",
      email_body:
        "Ada rekap BPJS yang belum ditandai terbayar. " <>
          "Buka halaman Penggajian → Rekap BPJS untuk memeriksanya.",
      path: "/hr/penggajian/rekap-bpjs?run_id=#{run.id}",
      entity_type: "payroll_run",
      entity_id: run.id,
      dedupe_key: "bpjs_recap_reminder:#{run.id}:#{institution}:H+#{offset}"
    })
  end

  ## THR (FR-22 Sprint 23 §6, kategori thr)
  # Email tidak pernah memuat nominal THR; alasan penolakan hanya
  # in-app untuk maker.

  @doc "Run THR diajukan -> pemegang payroll.approve (bukan maker/pengaju)."
  def thr_run_submitted(run, actor_user_id) do
    notify_permission_holders(
      "payroll.approve",
      %{
        event_type: "thr_run_submitted",
        category: "thr",
        title: "THR menunggu persetujuan Anda",
        body:
          "Run THR #{run.holiday_name} #{run.year} (hari raya " <>
            "#{Templates.format_date(run.holiday_date)}, tanggal bayar " <>
            "#{Templates.format_date(run.payment_date)}) diajukan untuk " <>
            "persetujuan. Periksa snapshot total, pengecualian, daftar " <>
            "belum berhak, dan perbandingan run THR sebelumnya.",
        email_body:
          "Ada run THR yang menunggu persetujuan Anda. " <>
            "Buka halaman Penggajian → THR untuk memeriksanya.",
        path: "/hr/penggajian/thr/#{run.id}",
        entity_type: "thr_run",
        entity_id: run.id,
        dedupe_key: "thr_run_submitted:#{run.id}:#{run.submitted_at}"
      },
      exclude_user_ids: [actor_user_id]
    )
  end

  @doc "Run THR disetujui -> maker + pemegang payroll.manage."
  def thr_run_approved(run, actor_user_id) do
    thr_decision_notify(run, actor_user_id, %{
      event_type: "thr_run_approved",
      title: "THR disetujui pemeriksa",
      body:
        "Run THR #{run.holiday_name} #{run.year} disetujui pemeriksa " <>
          "dan siap diterbitkan (penyetuju tidak menerbitkan).",
      dedupe_key: "thr_run_approved:#{run.id}:#{run.approved_at}"
    })
  end

  @doc "Run THR ditolak -> maker + payroll.manage; alasan di in-app saja."
  def thr_run_rejected(run, actor_user_id, reason) do
    thr_decision_notify(run, actor_user_id, %{
      event_type: "thr_run_rejected",
      title: "THR ditolak pemeriksa, kembali draf",
      body:
        "Run THR #{run.holiday_name} #{run.year} ditolak pemeriksa " <>
          "dan kembali draf. Alasan: #{reason}",
      dedupe_key: "thr_run_rejected:#{run.id}:#{System.unique_integer([:positive])}"
    })
  end

  defp thr_decision_notify(run, actor_user_id, attrs) do
    attrs =
      Map.merge(
        %{
          category: "thr",
          email_body:
            "Ada keputusan pemeriksa atas run THR. " <>
              "Buka halaman Penggajian → THR untuk melihatnya.",
          path: "/hr/penggajian/thr/#{run.id}",
          entity_type: "thr_run",
          entity_id: run.id
        },
        attrs
      )

    maker_ids =
      [run.created_by_id, run.last_edited_by_id]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.reject(&(&1 == actor_user_id))

    {:ok, maker_result} = Notifications.notify(maker_ids, attrs)

    manage_result =
      notify_permission_holders("payroll.manage", attrs, exclude_user_ids: [actor_user_id])

    Notifications.merge_results([
      Map.put(maker_result, :skipped_without_account, 0),
      manage_result
    ])
  end

  @doc """
  Slip THR terbit -> karyawan penerima. Tanpa nominal di in-app
  maupun email; catatan pajak ada di slip THR karyawan.
  """
  def thr_payslips_published(run, payslips) do
    attrs = %{
      event_type: "thr_payslip_published",
      category: "thr",
      title: "Slip THR #{run.holiday_name} #{run.year} sudah terbit",
      body:
        "Slip THR #{run.holiday_name} #{run.year} sudah terbit " <>
          "(tanggal bayar #{Templates.format_date(run.payment_date)}). " <>
          "Buka Slip Gaji Saya untuk melihatnya. PPh 21 THR dipotong " <>
          "bersama gaji bulan pembayaran, bukan di slip THR.",
      email_body: "Slip THR Anda sudah terbit. Buka Slip Gaji Saya untuk melihatnya.",
      path: "/slip-gaji-saya",
      entity_type: "thr_run",
      entity_id: run.id,
      dedupe_key: "thr_payslip_published:#{run.id}"
    }

    payslips
    |> Enum.map(fn payslip ->
      {:ok, result} = Notifications.notify_employee(payslip.employee_id, attrs)
      result
    end)
    |> Notifications.merge_results()
  end

  @doc """
  Pengingat H-30/H-14/H-7 hari raya bila belum ada run THR terbit
  untuk hari raya itu (FR-22 §4.1) -> payroll.manage +
  payroll.approve, dedupe per run + jarak. Tanggal hari raya
  diisi HR di run; tanpa run sistem tidak mengarang tanggal.
  """
  def thr_reminder(run, offset) do
    attrs = %{
      event_type: "thr_reminder",
      category: "thr",
      title: "THR #{run.holiday_name} #{run.year} belum terbit (H-#{offset})",
      body:
        "Hari raya #{run.holiday_name} #{Templates.format_date(run.holiday_date)} " <>
          "tinggal #{offset} hari dan belum ada run THR terbit untuk " <>
          "hari raya itu. Tanggal bayar run ini " <>
          "#{Templates.format_date(run.payment_date)} (paling lambat H-7). " <>
          "Buka Penggajian → THR untuk menuntaskannya.",
      email_body:
        "Ada run THR yang belum terbit menjelang hari raya. " <>
          "Buka halaman Penggajian → THR untuk memeriksanya.",
      path: "/hr/penggajian/thr/#{run.id}",
      entity_type: "thr_run",
      entity_id: run.id,
      dedupe_key: "thr_reminder:#{run.id}:H-#{offset}"
    }

    results =
      Enum.map(["payroll.manage", "payroll.approve"], fn permission ->
        notify_permission_holders(permission, attrs)
      end)

    Notifications.merge_results(results)
  end

  ## Reimbursement (FR-24 Sprint 24)

  # Email selalu netral: tanpa nominal, tanpa keperluan, tanpa
  # nama (aturan lama nominal tidak pernah di email).
  @reimbursement_email "Ada kabar reimbursement di HRIS. Buka halaman Klaim Saya / panel reimbursement untuk melihat rinciannya."

  defp reimbursement_attrs(claim, event_type, title, body, path, dedupe) do
    %{
      event_type: event_type,
      category: "reimbursement",
      title: title,
      body: body,
      email_body: @reimbursement_email,
      path: path,
      entity_type: "reimbursement_claim",
      entity_id: claim.id,
      dedupe_key: dedupe
    }
  end

  @doc "Klaim baru -> atasan snapshot, atau pemegang reimbursement.manage (tanpa atasan/langsung HR)."
  def reimbursement_created(claim) do
    employee = employee!(claim.employee_id)
    label = "klaim reimbursement #{claim.category_name} #{employee.name}"

    if claim.status == "menunggu_atasan" do
      queue_notify(claim, "reimbursement.manage", %{
        supervisor:
          reimbursement_attrs(
            claim,
            "reimbursement_pending_supervisor",
            "Klaim reimbursement menunggu persetujuan",
            "Pengajuan #{label} menunggu persetujuan Anda.",
            "/atasan/klaim",
            "reimbursement_pending_supervisor:#{claim.id}"
          ),
        hr_no_supervisor:
          reimbursement_attrs(
            claim,
            "reimbursement_pending_hr",
            "Klaim reimbursement menunggu persetujuan HR",
            "Tanpa atasan: pengajuan #{label} menunggu persetujuan HR.",
            "/hr/reimbursement",
            "reimbursement_pending_hr:#{claim.id}"
          ),
        hr_diverted: fn supervisor_name ->
          reimbursement_attrs(
            claim,
            "reimbursement_pending_hr",
            "Klaim reimbursement menunggu tahap atasan",
            "Atasan #{supervisor_name} belum punya akun aktif; pengajuan #{label} menunggu tahap atasan.",
            "/hr/reimbursement",
            "reimbursement_pending_hr:#{claim.id}"
          )
        end
      })
    else
      prefix = if claim.supervisor_missing, do: "Tanpa atasan: ", else: ""

      notify_permission_holders(
        "reimbursement.manage",
        reimbursement_attrs(
          claim,
          "reimbursement_pending_hr",
          "Klaim reimbursement menunggu persetujuan HR",
          "#{prefix}Pengajuan #{label} menunggu persetujuan HR.",
          "/hr/reimbursement",
          "reimbursement_pending_hr:#{claim.id}"
        ),
        exclude_user_ids: [employee.user_id, claim.submitted_by_id]
      )
    end
  end

  @doc "Atasan menyetujui -> pemegang reimbursement.manage + pemohon."
  def reimbursement_supervisor_approved(claim, actor_user_id) do
    employee = employee!(claim.employee_id)

    hr_result =
      notify_permission_holders(
        "reimbursement.manage",
        reimbursement_attrs(
          claim,
          "reimbursement_pending_hr",
          "Klaim reimbursement menunggu persetujuan HR",
          "Pengajuan klaim reimbursement #{claim.category_name} #{employee.name} disetujui atasan dan menunggu persetujuan HR.",
          "/hr/reimbursement",
          "reimbursement_pending_hr:#{claim.id}"
        ),
        exclude_user_ids: [actor_user_id, employee.user_id]
      )

    applicant_result =
      applicant_decision(
        employee,
        actor_user_id,
        reimbursement_attrs(
          claim,
          "reimbursement_approved_supervisor",
          "Klaim reimbursement disetujui atasan",
          "Klaim reimbursement #{claim.category_name} Anda disetujui atasan, menunggu persetujuan HR.",
          "/klaim-saya",
          "reimbursement_approved_supervisor:#{claim.id}"
        )
      )

    Notifications.merge_results([hr_result, applicant_result])
  end

  @doc "Klaim ditolak (atasan/HR) -> pemohon, alasan ikut (miliknya sendiri)."
  def reimbursement_rejected(claim, actor_user_id) do
    employee = employee!(claim.employee_id)

    applicant_decision(
      employee,
      actor_user_id,
      reimbursement_attrs(
        claim,
        "reimbursement_rejected",
        "Klaim reimbursement ditolak",
        "Klaim reimbursement #{claim.category_name} Anda ditolak. Alasan: #{claim.rejection_reason}",
        "/klaim-saya",
        "reimbursement_rejected:#{claim.id}"
      )
    )
  end

  @doc "HR menyetujui -> pemohon (jalur cair disebut, nominal tidak di email)."
  def reimbursement_approved(claim, actor_user_id) do
    employee = employee!(claim.employee_id)

    jalur =
      if claim.payout_method == "transfer_manual",
        do: "cair lewat transfer manual",
        else: "cair lewat payroll berikutnya"

    applicant_decision(
      employee,
      actor_user_id,
      reimbursement_attrs(
        claim,
        "reimbursement_approved",
        "Klaim reimbursement disetujui",
        "Klaim reimbursement #{claim.category_name} Anda disetujui dan akan #{jalur}.",
        "/klaim-saya",
        "reimbursement_approved:#{claim.id}"
      )
    )
  end

  @doc "Klaim cair (payroll terbit/transfer manual) -> pemohon."
  def reimbursement_paid(claim, actor_user_id) do
    employee = employee!(claim.employee_id)

    applicant_decision(
      employee,
      actor_user_id,
      reimbursement_attrs(
        claim,
        "reimbursement_paid",
        "Klaim reimbursement cair",
        "Klaim reimbursement #{claim.category_name} Anda sudah cair.",
        "/klaim-saya",
        "reimbursement_paid:#{claim.id}"
      )
    )
  end

  @doc "Klaim dibatalkan pengaju -> pemegang reimbursement.manage."
  def reimbursement_cancelled(claim, actor_user_id) do
    employee = employee!(claim.employee_id)

    notify_permission_holders(
      "reimbursement.manage",
      reimbursement_attrs(
        claim,
        "reimbursement_cancelled",
        "Klaim reimbursement dibatalkan",
        "Pengajuan klaim reimbursement #{claim.category_name} #{employee.name} dibatalkan pengaju.",
        "/hr/reimbursement",
        "reimbursement_cancelled:#{claim.id}"
      ),
      exclude_user_ids: [actor_user_id, employee.user_id]
    )
  end

  ## Kasbon (FR-25 Sprint 24)

  # Email selalu netral: tanpa nominal, tanpa alasan keperluan,
  # tanpa nama. Isi in-app juga tanpa nominal/alasan; atasan
  # tidak pernah menerima kabar kasbon bawahannya.
  @loan_email "Ada kabar kasbon di HRIS. Buka halaman Klaim & Kasbon Saya / panel kasbon untuk melihat rinciannya."

  defp loan_attrs(loan, event_type, title, body, path, dedupe) do
    %{
      event_type: event_type,
      category: "kasbon",
      title: title,
      body: body,
      email_body: @loan_email,
      path: path,
      entity_type: "employee_loan",
      entity_id: loan.id,
      dedupe_key: dedupe
    }
  end

  defp loan_managers(loan, actor_user_id, event_type, title, body, dedupe) do
    employee = employee!(loan.employee_id)

    notify_permission_holders(
      "loans.manage",
      loan_attrs(loan, event_type, title, body, "/hr/kasbon", dedupe),
      exclude_user_ids: [actor_user_id, employee.user_id]
    )
  end

  defp loan_employee(loan, actor_user_id, event_type, title, body, dedupe) do
    employee = employee!(loan.employee_id)

    applicant_decision(
      employee,
      actor_user_id,
      loan_attrs(loan, event_type, title, body, "/klaim-saya", dedupe)
    )
  end

  @doc "Pengajuan kasbon baru -> pemegang loans.manage (bukan atasan)."
  def loan_submitted(loan, actor_user_id) do
    employee = employee!(loan.employee_id)

    loan_managers(
      loan,
      actor_user_id,
      "loan_submitted",
      "Pengajuan kasbon menunggu pemeriksaan",
      "Pengajuan kasbon #{employee.name} menunggu pemeriksaan HR.",
      "loan_submitted:#{loan.id}"
    )
  end

  @doc "Sudah diperiksa -> loans.manage lain (penyetuju kedua) + pemohon."
  def loan_reviewed(loan, actor_user_id) do
    employee = employee!(loan.employee_id)

    managers =
      loan_managers(
        loan,
        actor_user_id,
        "loan_reviewed",
        "Kasbon menunggu persetujuan kedua",
        "Pengajuan kasbon #{employee.name} sudah diperiksa dan menunggu persetujuan kedua.",
        "loan_reviewed:#{loan.id}"
      )

    applicant =
      loan_employee(
        loan,
        actor_user_id,
        "loan_reviewed",
        "Kasbon sudah diperiksa",
        "Pengajuan kasbon Anda sudah diperiksa HR, menunggu persetujuan kedua.",
        "loan_reviewed_employee:#{loan.id}"
      )

    Notifications.merge_results([managers, applicant])
  end

  @doc "Disetujui penyetuju kedua -> pemohon (kesepakatan menunggu)."
  def loan_approved(loan, actor_user_id) do
    loan_employee(
      loan,
      actor_user_id,
      "loan_approved",
      "Kasbon disetujui — kesepakatan menunggu",
      "Pengajuan kasbon Anda disetujui. Buka Klaim & Kasbon Saya untuk membaca " <>
        "ringkasan kesepakatan dan menyetujui pemotongan cicilan.",
      "loan_approved:#{loan.id}"
    )
  end

  @doc "Ditolak -> pemohon, alasan ikut (miliknya sendiri; email tetap netral)."
  def loan_rejected(loan, actor_user_id) do
    loan_employee(
      loan,
      actor_user_id,
      "loan_rejected",
      "Kasbon ditolak",
      "Pengajuan kasbon Anda ditolak. Alasan: #{loan.rejection_reason}",
      "loan_rejected:#{loan.id}"
    )
  end

  @doc "Kesepakatan terpenuhi -> loans.manage (siap cair)."
  def loan_agreement_done(loan, actor_user_id) do
    employee = employee!(loan.employee_id)

    loan_managers(
      loan,
      actor_user_id,
      "loan_agreement_done",
      "Kasbon siap cair",
      "Kesepakatan kasbon #{employee.name} terpenuhi dan siap dicairkan.",
      "loan_agreement_done:#{loan.id}"
    )
  end

  @doc "Cair tercatat -> pemohon."
  def loan_disbursed(loan, actor_user_id) do
    loan_employee(
      loan,
      actor_user_id,
      "loan_disbursed",
      "Kasbon cair",
      "Kasbon Anda sudah dicairkan dan cicilannya akan dipotong lewat slip gaji.",
      "loan_disbursed:#{loan.id}"
    )
  end

  @doc "Dibatalkan sebelum cair -> loans.manage + pemohon (yang bukan pelaku)."
  def loan_cancelled(loan, actor_user_id) do
    employee = employee!(loan.employee_id)

    managers =
      loan_managers(
        loan,
        actor_user_id,
        "loan_cancelled",
        "Kasbon dibatalkan",
        "Pengajuan kasbon #{employee.name} dibatalkan sebelum cair.",
        "loan_cancelled:#{loan.id}"
      )

    applicant =
      loan_employee(
        loan,
        actor_user_id,
        "loan_cancelled",
        "Kasbon dibatalkan",
        "Pengajuan kasbon Anda dibatalkan sebelum cair.",
        "loan_cancelled_employee:#{loan.id}"
      )

    Notifications.merge_results([managers, applicant])
  end

  @doc "Cicilan menyusut batas 50% Pasal 65 -> loans.manage + pemohon, per cicilan."
  def loan_installment_capped(loan, repayment, actor_user_id) do
    employee = employee!(loan.employee_id)

    managers =
      loan_managers(
        loan,
        actor_user_id,
        "loan_installment_capped",
        "Cicilan kasbon dikurangi batas 50%",
        "Cicilan kasbon #{employee.name} periode ini dikurangi batas 50% " <>
          "PP 36/2021 Pasal 65; selisihnya bergeser ke periode berikutnya.",
        "loan_installment_capped:#{repayment.id}"
      )

    applicant =
      loan_employee(
        loan,
        actor_user_id,
        "loan_installment_capped",
        "Cicilan kasbon dikurangi batas 50%",
        "Cicilan kasbon Anda periode ini dikurangi batas 50% PP 36/2021 " <>
          "Pasal 65; selisihnya bergeser ke periode berikutnya, tanpa denda/bunga.",
        "loan_installment_capped_employee:#{repayment.id}"
      )

    Notifications.merge_results([managers, applicant])
  end

  @doc "Jadwal memanjang -> loans.manage."
  def loan_overdue_schedule(loan, actor_user_id) do
    employee = employee!(loan.employee_id)

    loan_managers(
      loan,
      actor_user_id,
      "loan_overdue_schedule",
      "Kasbon menunggak jadwal",
      "Jadwal cicilan kasbon #{employee.name} memanjang melewati tenor awal " <>
        "(menunggak jadwal, tanpa denda/bunga).",
      "loan_overdue_schedule:#{loan.id}:#{loan.installments_paid_count}"
    )
  end

  @doc "Lunas -> pemohon + loans.manage."
  def loan_paid_off(loan, actor_user_id) do
    employee = employee!(loan.employee_id)

    managers =
      loan_managers(
        loan,
        actor_user_id,
        "loan_paid_off",
        "Kasbon lunas",
        "Kasbon #{employee.name} sudah lunas.",
        "loan_paid_off:#{loan.id}"
      )

    applicant =
      loan_employee(
        loan,
        actor_user_id,
        "loan_paid_off",
        "Kasbon lunas",
        "Kasbon Anda sudah lunas. Terima kasih.",
        "loan_paid_off_employee:#{loan.id}"
      )

    Notifications.merge_results([managers, applicant])
  end

  @doc "Penghapusan diajukan -> loans.manage lain (persetujuan kedua)."
  def loan_writeoff_requested(loan, actor_user_id) do
    employee = employee!(loan.employee_id)

    loan_managers(
      loan,
      actor_user_id,
      "loan_writeoff_requested",
      "Penghapusan kasbon menunggu persetujuan kedua",
      "Penghapusan sisa kasbon #{employee.name} diajukan dan menunggu persetujuan kedua.",
      "loan_writeoff_requested:#{loan.id}:#{loan.writeoff_requested_at}"
    )
  end

  @doc "Dihapuskan -> pemohon + loans.manage."
  def loan_writeoff_approved(loan, actor_user_id) do
    employee = employee!(loan.employee_id)

    managers =
      loan_managers(
        loan,
        actor_user_id,
        "loan_writeoff_approved",
        "Kasbon dihapuskan",
        "Sisa kasbon #{employee.name} dihapuskan perusahaan dengan persetujuan kedua.",
        "loan_writeoff_approved:#{loan.id}"
      )

    applicant =
      loan_employee(
        loan,
        actor_user_id,
        "loan_writeoff_approved",
        "Kasbon dihapuskan",
        "Sisa kasbon Anda dihapuskan perusahaan.",
        "loan_writeoff_approved_employee:#{loan.id}"
      )

    Notifications.merge_results([managers, applicant])
  end

  @doc "Penyelesaian keluar dicatat -> loans.manage lain."
  def loan_exit_settlement(loan, actor_user_id) do
    employee = employee!(loan.employee_id)

    loan_managers(
      loan,
      actor_user_id,
      "loan_exit_settlement",
      "Penyelesaian kasbon karyawan keluar dicatat",
      "Pilihan penyelesaian sisa kasbon #{employee.name} sudah dicatat HR.",
      "loan_exit_settlement:#{loan.id}:#{loan.exit_settlement_at}"
    )
  end

  ## Resolusi penerima antrean (dipakai pengingat antrean §7.5)

  @doc """
  Kelompok penerima tahap antrean saat ini untuk pengajuan lembur/
  cuti: `[{recipient_user_ids, variant}]` dengan variant
  `:supervisor | :hr_no_supervisor | :hr_diverted | :hr_stage`.
  Pemohon selalu dilewati.
  """
  def overtime_queue_groups(request), do: queue_groups(request, "overtime.approve_hr")
  def leave_queue_groups(request), do: queue_groups(request, "leave.approve_hr")
  def reimbursement_queue_groups(claim), do: queue_groups(claim, "reimbursement.manage")

  @doc "Penerima pengingat antrean kasbon: pemegang loans.manage selain pemohon (atasan tidak pernah)."
  def loan_queue_groups(loan) do
    employee = employee!(loan.employee_id)

    ids =
      "loans.manage"
      |> Authorization.users_with_permission()
      |> Enum.map(& &1.id)
      |> Enum.reject(&(&1 == employee.user_id))

    [{ids, :hr_stage}]
  end

  def correction_queue_groups(correction) do
    employee = employee!(correction.employee_id)

    ids =
      "attendance.correct"
      |> Authorization.users_with_permission()
      |> Enum.map(& &1.id)
      |> Enum.reject(&(&1 == employee.user_id))

    [{ids, :hr_stage}]
  end

  defp queue_groups(request, permission) do
    employee = employee!(request.employee_id)

    case request.status do
      "menunggu_hr" ->
        ids =
          permission
          |> Authorization.users_with_permission()
          |> Enum.map(& &1.id)
          |> Enum.reject(&(&1 == employee.user_id))

        [{ids, :hr_stage}]

      "menunggu_atasan" ->
        supervisor_groups(request, permission, employee)

      _other ->
        []
    end
  end

  defp supervisor_groups(request, permission, employee) do
    case Notifications.active_user_id_for_employee(request.supervisor_id) do
      nil ->
        ids =
          permission
          |> Authorization.users_with_permission()
          |> Enum.map(& &1.id)
          |> Enum.reject(&(&1 == employee.user_id))

        [{ids, :hr_diverted}]

      supervisor_user_id ->
        [{[supervisor_user_id], :supervisor}]
    end
  end

  ## Pembantu internal

  # Kabar antrean awal tahap atasan/HR tanpa atasan/atasan tanpa akun.
  defp queue_notify(request, permission, templates) do
    employee = employee!(request.employee_id)

    cond do
      is_nil(request.supervisor_id) ->
        notify_permission_holders(permission, templates.hr_no_supervisor,
          exclude_user_ids: [employee.user_id]
        )

      true ->
        case Notifications.active_user_id_for_employee(request.supervisor_id) do
          nil ->
            supervisor_name =
              case Repo.get(Employee, request.supervisor_id) do
                %Employee{name: name} -> name
                nil -> "-"
              end

            notify_permission_holders(permission, templates.hr_diverted.(supervisor_name),
              exclude_user_ids: [employee.user_id]
            )

          supervisor_user_id ->
            {:ok, result} = Notifications.notify([supervisor_user_id], templates.supervisor)
            Map.put(result, :skipped_without_account, 0)
        end
    end
  end

  @doc "Kabari semua pemegang permission aktif, dikurangi `exclude_user_ids` (pelaku/pemohon)."
  def notify_permission_holders(permission, attrs, opts \\ []) do
    exclude = Keyword.get(opts, :exclude_user_ids, []) |> Enum.reject(&is_nil/1)

    ids =
      permission
      |> Authorization.users_with_permission()
      |> Enum.map(& &1.id)
      |> Enum.reject(&(&1 in exclude))

    {:ok, result} = Notifications.notify(ids, attrs)
    Map.put(result, :skipped_without_account, 0)
  end

  @doc "Kabari user aktif ber-role slug tertentu (HR/System Admin pengingat keadaan)."
  def notify_role_holders(slugs, attrs, opts \\ []) do
    exclude = Keyword.get(opts, :exclude_user_ids, []) |> Enum.reject(&is_nil/1)

    ids =
      slugs
      |> Authorization.users_with_role_slugs()
      |> Enum.map(& &1.id)
      |> Enum.reject(&(&1 in exclude))

    {:ok, result} = Notifications.notify(ids, attrs)
    Map.put(result, :skipped_without_account, 0)
  end

  defp applicant_decision(employee, actor_user_id, attrs) do
    {:ok, result} =
      Notifications.notify_employee(employee.id, attrs, exclude_user_ids: [actor_user_id])

    result
  end

  defp employee!(employee_id) do
    Repo.one!(from e in Employee, where: e.id == ^employee_id)
  end
end
