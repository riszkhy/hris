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
    label = Templates.leave_label(request)
    when_text = Templates.leave_when(request)
    sudden? = request.leave_type == "izin_mendadak"

    queue_notify(request, "leave.approve_hr", %{
      supervisor: %{
        event_type: "leave_pending_supervisor",
        category: "approval",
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
        category: "approval",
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
          category: "approval",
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

    if request.leave_type == "izin_mendadak" do
      # C6: izin mendadak cukup atasan, final. HR tidak dikabari.
      applicant_decision(employee, actor_user_id, %{
        event_type: "leave_approved_supervisor",
        category: "keputusan",
        title: "Izin mendadak disetujui",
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
            category: "approval",
            title: "#{Templates.leave_label(request)} menunggu persetujuan HR",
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
            category: "keputusan",
            title: "#{Templates.leave_label(request)} disetujui atasan",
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
      category: "keputusan",
      title: "#{Templates.leave_label(request)} ditolak atasan",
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
      category: "keputusan",
      title: "#{Templates.leave_label(request)} disetujui",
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
      category: "keputusan",
      title: "#{Templates.leave_label(request)} ditolak HR",
      body:
        "Pengajuan #{Templates.leave_when(request)} Anda ditolak HR. " <>
          "Alasan: #{request.rejection_reason}",
      path: "/cuti-saya",
      entity_type: "leave_request",
      entity_id: request.id,
      dedupe_key: "leave_rejected_hr:#{request.id}"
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

  ## Resolusi penerima antrean (dipakai pengingat antrean §7.5)

  @doc """
  Kelompok penerima tahap antrean saat ini untuk pengajuan lembur/
  cuti: `[{recipient_user_ids, variant}]` dengan variant
  `:supervisor | :hr_no_supervisor | :hr_diverted | :hr_stage`.
  Pemohon selalu dilewati.
  """
  def overtime_queue_groups(request), do: queue_groups(request, "overtime.approve_hr")
  def leave_queue_groups(request), do: queue_groups(request, "leave.approve_hr")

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
