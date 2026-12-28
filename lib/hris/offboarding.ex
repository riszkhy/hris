defmodule Hris.Offboarding do
  @moduledoc """
  Offboarding karyawan (FR-16 Sprint 18, disetujui Riszkhy 23 Des
  2026 termasuk semua default usulan spesifikasi Sprint 18).

  Keputusan yang mengikat (OI-41..OI-46):

  - Lima jenis keluar resign/kontrak_selesai/pensiun/phk/
    meninggal. Jenis terlihat pemegang `offboarding.view` (dan di
    laporan sebagai kategori turnover); rincian alasan + catatan
    exit interview hanya `offboarding.manage`; jenis tidak pernah
    masuk notifikasi/email/panel dashboard, rincian tidak masuk
    layar atasan/karyawan/laporan.
  - Template bawaan manufaktur 14 tugas ter-seed idempoten saat
    bootstrap; tugas tersalin snapshot saat dimulai, disaring
    status karyawan + jenis keluar. Tugas karyawan tidak pernah
    tersalin untuk meninggal. Tugas sensitif (penyelesaian hak,
    exit interview) hanya terlihat/dicentang manage; progres
    atasan/karyawan dihitung dari tugas yang terlihatnya.
  - Pemicu manual HR saja dengan `effective_on` hari kerja
    terakhir; kontrak mau berakhir hanya sinyal panel. Memulai
    tidak menonaktifkan apa pun.
  - Enam tugas otomatis dihitung dari data nyata setiap dibaca
    (akun nonaktif, karyawan nonaktif, shift berakhir, snapshot
    sisa cuti tercatat, slip terakhir terbit, paklaring
    terarsip jenis dokumen baru OI-45); tidak bisa dicentang
    manual, data hilang kembali belum berpenanda.
  - Penonaktifan akun/karyawan manual HR dari detail sesudah
    hari terakhir (lebih awal wajib alasan, OI-43) lewat jalur
    Setting yang sama: token sesi terhapus, guard akun sendiri +
    System Admin aktif terakhir. Worker tidak menonaktifkan
    otomatis. Pembatalan tidak mengaktifkan kembali apa pun.
  - Payroll hanya penanda periode/slip terakhir; pesangon,
    kompensasi PKWT, dan pembayaran sisa cuti tidak dihitung
    sistem (nominal TBD/HR, tugas manual penyelesaian hak).
    Saldo cuti Harian berpenanda TBD, bukan angka karangan.
  - Karyawan dikabari kecuali meninggal, HR bisa mematikan per
    kasus (OI-46); tanpa kabar, menu/akses Offboarding Saya
    tertutup. Mantan karyawan tidak punya akses sesudah akun
    nonaktif (OI-44), salinan slip/paklaring diserahkan HR.
  - Permission `offboarding.view`/`offboarding.manage` (33->35);
    atasan/karyawan/penunjuk akun lewat hubungan karyawan, satu
    fungsi otorisasi `can_view_offboarding?/2`.
  - Notifikasi kategori `offboarding` netral: nama hanya in-app,
    email memakai `email_body` tanpa nama/jenis/alasan.
  """

  import Ecto.Query, warn: false
  require Logger

  alias Hris.Accounts.User
  alias Hris.Appraisal.Cycle
  alias Hris.Appraisal.Participant, as: AppraisalParticipant
  alias Hris.Attendance
  alias Hris.Authorization
  alias Hris.Documents.EmployeeDocument
  alias Hris.Employees.Employee
  alias Hris.Leave
  alias Hris.Leave.Request, as: LeaveRequest
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Onboarding.EmployeeOnboarding
  alias Hris.Overtime.Request, as: OvertimeRequest
  alias Hris.Payroll
  alias Hris.Payroll.{Payslip, Run}
  alias Hris.Repo
  alias Hris.Scheduling
  alias Hris.Scheduling.ShiftAssignment
  alias Hris.Setting
  alias Hris.Training.{Participant, Session}

  alias Hris.Offboarding.{
    EmployeeOffboarding,
    History,
    Task,
    Template,
    TemplateTask
  }

  @default_template_name "Offboarding Karyawan (Manufaktur)"

  @not_meninggal ["resign", "kontrak_selesai", "pensiun", "phk"]
  @exit_interview_types ["resign", "kontrak_selesai", "pensiun"]
  @tetap_kontrak ["tetap", "kontrak"]

  # {judul, penanggung jawab, label, offset hari dari hari
  # terakhir, jenis, status berlaku, jenis keluar berlaku,
  # sensitif, penjelasan}
  @default_tasks [
    {"Serah terima pekerjaan dan dokumen kerja ke pengganti/atasan", "atasan", nil, 0, "manual",
     [], @not_meninggal, false, nil},
    {"Serah terima APD dan seragam", "label", "Gudang APD", 0, "manual", [], [], false, nil},
    {"Pengembalian kunci, kartu akses, dan barang perusahaan lain", "hr", nil, 0, "manual", [],
     [], false, nil},
    {"Penugasan shift berakhir pada hari terakhir", "hr", nil, 0, "shift_ended", [], [], false,
     nil},
    {"Sisa saldo cuti tercatat untuk penyelesaian", "hr", nil, 3, "leave_balance_recorded",
     @tetap_kontrak, [], false,
     "Snapshot sisa cuti bahan keputusan HR; pembayaran sisa cuti tidak dihitung sistem (TBD/HR)."},
    {"Slip gaji terakhir terbit dan salinannya diserahkan", "hr", nil, 7,
     "final_payslip_published", [], [], false,
     "Salinan diserahkan HR di luar akun; sesudah akun nonaktif karyawan tidak bisa mengunduhnya lagi."},
    {"Penyelesaian hak karyawan ditangani HR (pesangon/kompensasi bila berlaku, di luar sistem)",
     "hr", nil, 14, "manual", @tetap_kontrak, [], true,
     "Nominal pesangon/kompensasi ditangani HR di luar sistem (TBD/HR); sistem tidak menghitungnya."},
    {"Paklaring / surat keterangan kerja terbit dan terarsip", "hr", nil, 7, "paklaring_archived",
     [], @not_meninggal, false,
     "Unggah sebagai dokumen jenis Paklaring di halaman dokumen karyawan, salinannya diserahkan HR."},
    {"Kepesertaan BPJS dinonaktifkan/dialihkan sesuai ketentuan", "hr", nil, 14, "manual", [], [],
     false, nil},
    {"Exit interview terlaksana", "hr", nil, -1, "manual", [], @exit_interview_types, true,
     "Catatan hasil exit interview hanya terlihat HR (offboarding.manage)."},
    {"Akun HRIS dinonaktifkan", "hr", nil, 1, "account_deactivated", [], [], false,
     "Urutan aman: slip terakhir terbit dan salinannya diserahkan dulu, baru akun dinonaktifkan."},
    {"Data karyawan dinonaktifkan", "hr", nil, 1, "employee_deactivated", [], [], false, nil},
    {"Bawahan dialihkan ke atasan baru (bila punya bawahan)", "hr", nil, 0, "manual", [], [],
     false, "Lewati beralasan bila karyawan tidak punya bawahan."},
    {"Konfirmasi penutupan proses keluar", "hr", nil, 14, "manual", [], [], false, nil}
  ]

  ## Permission & akses

  @doc "True bila actor boleh melihat modul offboarding HR (view atau manage)."
  def can_view?(actor),
    do:
      Authorization.can?(actor, "offboarding.view") or
        Authorization.can?(actor, "offboarding.manage")

  @doc "True bila actor boleh mengelola template & offboarding + lihat rincian alasan."
  def can_manage?(actor), do: Authorization.can?(actor, "offboarding.manage")

  defp ensure_manage(actor) do
    if can_manage?(actor), do: :ok, else: {:error, :unauthorized}
  end

  @doc "Data karyawan terhubung ke akun actor, atau nil."
  def employee_for_actor(%User{id: user_id}), do: Scheduling.employee_for_user(user_id)
  def employee_for_actor(_actor), do: nil

  @doc """
  Flag menu sidebar: Offboarding Saya hanya bila ada offboarding
  berjalan miliknya yang dikabari (bukan meninggal, OI-46) atau
  tugas berjalan non-sensitif yang ditunjuk ke akunnya;
  Offboarding Bawahan hanya bila ada bawahan snapshot yang
  offboardingnya berjalan. Navigasi bawah HP tetap 6.
  """
  def menu_flags(%User{status: "aktif"} = user) do
    employee = employee_for_actor(user)

    own =
      (employee &&
         Repo.exists?(
           from o in EmployeeOffboarding,
             where:
               o.employee_id == ^employee.id and o.status == "berjalan" and
                 o.notify_employee == true and o.exit_type != "meninggal"
         )) ||
        Repo.exists?(
          from t in Task,
            join: o in EmployeeOffboarding,
            on: o.id == t.offboarding_id,
            where:
              t.assignee_user_id == ^user.id and o.status == "berjalan" and
                t.sensitive == false
        )

    atasan =
      employee &&
        Repo.exists?(
          from o in EmployeeOffboarding,
            where: o.supervisor_id == ^employee.id and o.status == "berjalan"
        )

    %{employee: !!own, atasan: !!atasan}
  end

  def menu_flags(_user), do: %{employee: false, atasan: false}

  @doc """
  Satu fungsi otorisasi per offboarding (spesifikasi §10.3),
  dipakai UI dan konteks: pemegang view/manage semua; karyawan
  dirinya hanya bila dikabari dan bukan meninggal; atasan
  langsung snapshot bawahannya; penunjuk akun offboarding
  tugasnya (karyawan yang tidak dikabari tetap tertutup).
  Selain itu tidak.
  """
  def access(actor, %EmployeeOffboarding{} = offboarding) do
    actor_employee = employee_for_actor(actor)
    own_employee? = not is_nil(actor_employee) and actor_employee.id == offboarding.employee_id
    notified? = offboarding.notify_employee and offboarding.exit_type != "meninggal"

    %{
      hr_view: can_view?(actor),
      hr_manage: can_manage?(actor),
      own: own_employee? and notified?,
      supervisor:
        not is_nil(actor_employee) and not is_nil(offboarding.supervisor_id) and
          actor_employee.id == offboarding.supervisor_id,
      assignee:
        not is_nil(actor) and (not own_employee? or notified?) and
          Repo.exists?(
            from t in Task,
              where:
                t.offboarding_id == ^offboarding.id and t.assignee_user_id == ^actor.id and
                  t.sensitive == false
          )
    }
  end

  def can_view_offboarding?(actor, %EmployeeOffboarding{} = offboarding) do
    access = access(actor, offboarding)
    access.hr_view or access.own or access.supervisor or access.assignee
  end

  def can_view_offboarding?(_actor, _offboarding), do: false

  @doc """
  True bila actor penanggung jawab tugas manual ini (§5.4):
  tugas sensitif hanya manage; penunjuk akun; atau menurut
  jenisnya — hr/label pemegang manage, atasan snapshot (tanpa
  atasan/akun atasan -> HR), karyawan dirinya sendiri selama
  dikabari dan bukan meninggal.
  """
  def can_complete_task?(actor, %EmployeeOffboarding{} = offboarding, %Task{} = task) do
    cond do
      is_nil(actor) or actor.status != "aktif" ->
        false

      task.sensitive ->
        can_manage?(actor)

      task.assignee_user_id == actor.id ->
        not (employee_user_id(offboarding) == actor.id and
               not (offboarding.notify_employee and offboarding.exit_type != "meninggal"))

      task.assignee_kind in ["hr", "label"] ->
        can_manage?(actor)

      task.assignee_kind == "atasan" ->
        supervisor_user_id(offboarding) == actor.id or
          (is_nil(supervisor_user_id(offboarding)) and can_manage?(actor))

      task.assignee_kind == "karyawan" ->
        offboarding.notify_employee and offboarding.exit_type != "meninggal" and
          employee_user_id(offboarding) == actor.id

      true ->
        false
    end
  end

  ## Template & seed

  def default_template_name, do: @default_template_name
  def default_tasks, do: @default_tasks

  @doc """
  Seed template bawaan manufaktur idempoten (bootstrap): yang
  sudah ada tidak diubah/diduplikat, suntingan HR tidak ditimpa
  deploy berikutnya (pola onboarding Sprint 17).
  """
  def seed_default_template! do
    case Repo.get_by(Template, name: @default_template_name) do
      %Template{} = template ->
        preload_template(template)

      nil ->
        {:ok, template} =
          Repo.transaction(fn ->
            {:ok, template} =
              %Template{}
              |> Template.changeset(%{
                name: @default_template_name,
                description:
                  "Checklist proses keluar karyawan manufaktur (OI-42): 14 tugas, " <>
                    "6 otomatis dari data nyata. Sunting sesuai kebutuhan perusahaan.",
                is_default: true,
                active: true
              })
              |> Repo.insert()

            @default_tasks
            |> Enum.with_index(1)
            |> Enum.each(fn {{title, kind, label, offset, task_kind, statuses, exit_types,
                              sensitive, description}, index} ->
              {:ok, _task} =
                %TemplateTask{template_id: template.id}
                |> TemplateTask.changeset(%{
                  title: title,
                  description: description,
                  assignee_kind: kind,
                  assignee_label: label,
                  due_offset_days: offset,
                  kind: task_kind,
                  applies_to_statuses: statuses,
                  applies_to_exit_types: exit_types,
                  sensitive: sensitive,
                  sort_order: index,
                  active: true
                })
                |> Repo.insert()
            end)

            template
          end)

        preload_template(template)
    end
  end

  @doc "Template bawaan aktif (yang dipakai offboarding baru), atau nil."
  def default_template do
    Template
    |> where([t], t.is_default == true and t.active == true)
    |> Repo.one()
    |> preload_template()
  end

  defp preload_template(nil), do: nil

  defp preload_template(%Template{} = template) do
    Repo.preload(
      template,
      [tasks: from(t in TemplateTask, order_by: [asc: t.sort_order, asc: t.id])],
      force: true
    )
  end

  def list_templates(actor) do
    if can_view?(actor) do
      Template
      |> order_by([t], desc: t.is_default, asc: t.name)
      |> Repo.all()
      |> Enum.map(&preload_template/1)
    else
      []
    end
  end

  def get_template(id) do
    case parse_id(id) do
      nil -> nil
      int -> Template |> Repo.get(int) |> preload_template()
    end
  end

  def change_template(%Template{} = template, attrs \\ %{}),
    do: Template.changeset(template, attrs)

  def change_template_task(%TemplateTask{} = task, attrs \\ %{}),
    do: TemplateTask.changeset(task, attrs)

  def update_template(actor, %Template{} = template, attrs) do
    with :ok <- ensure_manage(actor) do
      template
      |> Template.changeset(stringify_keys(attrs))
      |> Ecto.Changeset.put_change(:updated_by_id, actor.id)
      |> Repo.update()
      |> map_ok(&preload_template/1)
    end
  end

  def create_template_task(actor, %Template{} = template, attrs) do
    with :ok <- ensure_manage(actor) do
      %TemplateTask{template_id: template.id}
      |> TemplateTask.changeset(normalize_task_attrs(attrs))
      |> Repo.insert()
    end
  end

  def update_template_task(actor, %TemplateTask{} = task, attrs) do
    with :ok <- ensure_manage(actor) do
      task
      |> TemplateTask.changeset(normalize_task_attrs(attrs))
      |> Repo.update()
    end
  end

  @doc "Hapus tugas template; offboarding berjalan tidak berubah (snapshot, FK nilify)."
  def delete_template_task(actor, %TemplateTask{} = task) do
    with :ok <- ensure_manage(actor), do: Repo.delete(task)
  end

  def set_template_task_active(actor, %TemplateTask{} = task, active)
      when is_boolean(active) do
    with :ok <- ensure_manage(actor) do
      task |> Ecto.Changeset.change(%{active: active}) |> Repo.update()
    end
  end

  def get_template_task(id) do
    case parse_id(id) do
      nil -> nil
      int -> Repo.get(TemplateTask, int)
    end
  end

  # Form UI mengirim applies_to_* sebagai daftar checkbox (atau map
  # indeks dari Phoenix); kosong = semua. Kunci absen = tidak
  # diubah (update sebagian); form selalu mengirim penanda kosong.
  defp normalize_task_attrs(attrs) do
    attrs = stringify_keys(attrs)

    Enum.reduce(["applies_to_statuses", "applies_to_exit_types"], attrs, fn key, acc ->
      if Map.has_key?(acc, key) do
        values =
          case acc[key] do
            list when is_list(list) -> list
            map when is_map(map) -> map |> Map.values() |> List.flatten()
            _ -> []
          end

        Map.put(acc, key, values)
      else
        acc
      end
    end)
  end

  ## Mulai offboarding (§5.1)

  @doc """
  Pilihan karyawan untuk form mulai: semua karyawan termasuk
  nonaktif (susulan pencatatan §5.1), aktif dulu lalu nama.
  """
  def employee_options do
    Repo.all(
      from e in Employee,
        order_by: [desc: e.active, asc: e.name],
        select: {e.name, e.employee_code, e.active, e.id}
    )
    |> Enum.map(fn {name, code, active, id} ->
      {"#{name} (#{code})" <> if(active, do: "", else: " — nonaktif"), id}
    end)
  end

  @doc """
  Mulai offboarding manual HR (§5.1): karyawan, `exit_type`,
  `effective_on` (hari kerja terakhir, wajib, boleh lampau/
  mendatang), `notice_on` opsional, `exit_reason_detail`
  opsional (hanya manage), `notify_employee` (default menyala,
  meninggal selalu mati). Tidak menonaktifkan apa pun. Karyawan
  yang sudah punya offboarding berjalan ditolak
  `{:error, {:already_running, offboarding}}`.
  """
  def start_offboarding(actor, employee_id, attrs \\ %{}) do
    attrs = stringify_keys(attrs)

    with :ok <- ensure_manage(actor),
         %Employee{} = employee <- get_employee(employee_id),
         {:ok, exit_type} <- parse_exit_type(attrs["exit_type"]),
         {:ok, effective_on} <- parse_required_date(attrs["effective_on"]),
         {:ok, notice_on} <- parse_optional_date(attrs["notice_on"]),
         :ok <- ensure_maternity_ack(employee_id, effective_on, attrs) do
      notify_employee =
        exit_type != "meninggal" and parse_boolean(attrs["notify_employee"], true)

      Notifications.transact(fn ->
        do_start(actor, employee, %{
          exit_type: exit_type,
          effective_on: effective_on,
          notice_on: notice_on,
          exit_reason_detail: trim_or_nil(attrs["exit_reason_detail"]),
          notify_employee: notify_employee,
          maternity_ack_reason: trim_or_nil(attrs["maternity_ack_reason"])
        })
      end)
    else
      nil -> {:error, :employee_not_found}
      {:error, _} = error -> error
    end
  end

  # FR-21 §3.3: peringatan keras, bukan blokir mutlak — lanjut
  # wajib alasan tercatat.
  defp ensure_maternity_ack(employee_id, effective_on, attrs) do
    case Leave.maternity_offboarding_warning(employee_id, effective_on) do
      nil ->
        :ok

      _warning ->
        if trim_or_nil(attrs["maternity_ack_reason"]) do
          :ok
        else
          {:error, :maternity_ack_reason_required}
        end
    end
  end

  defp do_start(actor, %Employee{} = employee, params) do
    employee = Repo.preload(employee, [:department, :position, :supervisor])
    template = default_template()

    cond do
      is_nil(template) ->
        {:error, :template_missing}

      true ->
        template_tasks =
          Enum.filter(template.tasks, fn task ->
            task.active and
              TemplateTask.applies_to?(task, employee.status, params.exit_type) and
              not (params.exit_type == "meninggal" and task.assignee_kind == "karyawan")
          end)

        cond do
          template_tasks == [] ->
            {:error, :template_empty}

          running = running_for_employee(employee.id) ->
            {:error, {:already_running, running}}

          true ->
            insert_offboarding(actor, employee, template, template_tasks, params)
        end
    end
  end

  defp insert_offboarding(actor, employee, template, template_tasks, params) do
    attrs = %{
      employee_id: employee.id,
      template_id: template.id,
      exit_type: params.exit_type,
      notice_on: params.notice_on,
      effective_on: params.effective_on,
      exit_reason_detail: params.exit_reason_detail,
      notify_employee: params.notify_employee,
      status: "berjalan",
      snapshot_name: employee.name,
      snapshot_code: employee.employee_code,
      snapshot_department: employee.department && employee.department.name,
      snapshot_position: employee.position && employee.position.name,
      snapshot_status: employee.status,
      snapshot_supervisor_name: employee.supervisor && employee.supervisor.name,
      snapshot_hire_date: employee.hire_date,
      department_id: employee.department_id,
      position_id: employee.position_id,
      supervisor_id: employee.supervisor_id,
      started_by_id: actor && actor.id
    }

    case %EmployeeOffboarding{} |> EmployeeOffboarding.changeset(attrs) |> Repo.insert() do
      {:ok, offboarding} ->
        Enum.each(template_tasks, fn template_task ->
          {:ok, _task} =
            %Task{}
            |> Task.changeset(%{
              offboarding_id: offboarding.id,
              template_task_id: template_task.id,
              title: template_task.title,
              description: template_task.description,
              assignee_kind: template_task.assignee_kind,
              assignee_label: template_task.assignee_label,
              kind: template_task.kind,
              sensitive: template_task.sensitive,
              due_on: Date.add(params.effective_on, template_task.due_offset_days),
              sort_order: template_task.sort_order,
              status: "belum"
            })
            |> Repo.insert()
        end)

        history =
          insert_history!(offboarding, nil, actor, "dimulai", nil, "berjalan",
            detail:
              if(params.maternity_ack_reason,
                do:
                  "Dimulai manual oleh HR. Peringatan cuti melahirkan/keguguran " <>
                    "dilanjutkan beralasan: #{params.maternity_ack_reason}",
                else: "Dimulai manual oleh HR"
              )
          )

        offboarding = preload_offboarding(offboarding)
        notify_started(offboarding, actor, history)
        {:ok, offboarding}

      {:error, changeset} ->
        if running = running_for_employee(employee.id) do
          {:error, {:already_running, running}}
        else
          {:error, changeset}
        end
    end
  end

  ## Peringatan keterkaitan (§5.2) & penanda payroll (§7)

  @doc """
  Peringatan keterkaitan dari data nyata untuk karyawan +
  `effective_on` (pratinjau form mulai dan detail berjalan):
  appraisal/pelatihan berjalan, bawahan aktif, antrean
  persetujuan menunggu karyawan ini, cuti/lembur disetujui
  sesudah hari terakhir, onboarding masih berjalan. Peringatan
  saja — tidak memblokir, tidak mengubah modul lain. Hanya
  untuk layar HR (memuat nama bawahan/pengaju).
  """
  def warnings(employee_id, %Date{} = effective_on) do
    employee = get_employee(employee_id)

    if employee do
      [
        appraisal_warning(employee),
        training_warning(employee, effective_on),
        subordinates_warning(employee),
        approval_queue_warning(employee),
        future_approved_warning(employee, effective_on),
        onboarding_warning(employee),
        Leave.maternity_offboarding_warning(employee.id, effective_on)
      ]
      |> Enum.reject(&is_nil/1)
    else
      []
    end
  end

  def warnings(_employee_id, _effective_on), do: []

  defp appraisal_warning(employee) do
    cycles =
      Repo.all(
        from p in AppraisalParticipant,
          join: c in Cycle,
          on: c.id == p.cycle_id,
          where:
            p.employee_id == ^employee.id and c.status in ["berjalan", "kalibrasi"] and
              p.stage not in ["diterbitkan", "tidak_dinilai"],
          order_by: [asc: c.year, asc: c.id],
          select: {c.name, c.year}
      )

    if cycles == [] do
      nil
    else
      %{
        kind: :appraisal,
        title: "Appraisal berjalan belum diterbitkan",
        detail:
          "Karyawan peserta siklus appraisal yang belum diterbitkan. " <>
            "HR memutuskan di modul appraisal (mis. tidak dinilai beralasan).",
        items: Enum.map(cycles, fn {name, year} -> "#{name} (#{year})" end)
      }
    end
  end

  defp training_warning(employee, effective_on) do
    after_effective =
      effective_on
      |> Date.add(1)
      |> NaiveDateTime.new!(~T[00:00:00])
      |> Attendance.jakarta_to_utc()

    sessions =
      Repo.all(
        from p in Participant,
          join: s in Session,
          on: s.id == p.session_id,
          join: c in Hris.Training.Catalog,
          on: c.id == s.catalog_id,
          where:
            p.employee_id == ^employee.id and
              p.status in ["terdaftar", "daftar_tunggu"] and
              s.status in ["terjadwal", "berjalan"] and s.starts_at >= ^after_effective,
          order_by: [asc: s.starts_at],
          select: {c.title, s.starts_at}
      )

    if sessions == [] do
      nil
    else
      %{
        kind: :training,
        title: "Terdaftar pelatihan sesudah hari terakhir",
        detail:
          "Batalkan pendaftaran di modul pelatihan bila perlu; " <>
            "kursi daftar tunggu naik seperti biasa.",
        items:
          Enum.map(sessions, fn {title, starts_at} ->
            "#{title} — #{Attendance.format_jakarta_datetime(starts_at)} WIB"
          end)
      }
    end
  end

  defp subordinates_warning(employee) do
    subordinates =
      Repo.all(
        from e in Employee,
          where: e.supervisor_id == ^employee.id and e.active == true,
          order_by: [asc: e.name],
          select: e.name
      )

    if subordinates == [] do
      nil
    else
      %{
        kind: :subordinates,
        title: "Punya bawahan aktif (#{length(subordinates)})",
        detail:
          "Alihkan bawahan ke atasan baru sebelum hari terakhir (tugas pengalihan bawahan).",
        items: subordinates
      }
    end
  end

  defp approval_queue_warning(employee) do
    leave =
      Repo.all(
        from r in LeaveRequest,
          join: e in Employee,
          on: e.id == r.employee_id,
          where: r.supervisor_id == ^employee.id and r.status == "menunggu_atasan",
          order_by: [asc: r.inserted_at],
          select: e.name
      )

    overtime =
      Repo.all(
        from r in OvertimeRequest,
          join: e in Employee,
          on: e.id == r.employee_id,
          where: r.supervisor_id == ^employee.id and r.status == "menunggu_atasan",
          order_by: [asc: r.inserted_at],
          select: e.name
      )

    if leave == [] and overtime == [] do
      nil
    else
      %{
        kind: :approval_queue,
        title: "Antrean persetujuan menunggu karyawan ini",
        detail:
          "Antrean tidak dialihkan otomatis; putuskan sebelum hari terakhir " <>
            "atau HR/atasan lain menangani lewat jalur yang ada.",
        items: Enum.map(leave, &"Cuti #{&1}") ++ Enum.map(overtime, &"Lembur #{&1}")
      }
    end
  end

  defp future_approved_warning(employee, effective_on) do
    leave =
      Repo.all(
        from r in LeaveRequest,
          where:
            r.employee_id == ^employee.id and r.status == "disetujui" and
              r.end_date > ^effective_on,
          order_by: [asc: r.start_date],
          select: {r.start_date, r.end_date}
      )

    after_effective =
      effective_on
      |> Date.add(1)
      |> NaiveDateTime.new!(~T[00:00:00])
      |> Attendance.jakarta_to_utc()

    overtime =
      Repo.all(
        from r in OvertimeRequest,
          where:
            r.employee_id == ^employee.id and r.status == "disetujui" and
              r.planned_start_at >= ^after_effective,
          order_by: [asc: r.planned_start_at],
          select: r.planned_start_at
      )

    if leave == [] and overtime == [] do
      nil
    else
      %{
        kind: :future_approved,
        title: "Cuti/lembur disetujui sesudah hari terakhir",
        detail: "Batalkan/sesuaikan di modul cuti/lembur; offboarding tidak membatalkannya.",
        items:
          Enum.map(leave, fn {from, to} ->
            "Cuti #{format_date(from)} s.d. #{format_date(to)}"
          end) ++
            Enum.map(overtime, fn at ->
              "Lembur #{Attendance.format_jakarta_datetime(at)} WIB"
            end)
      }
    end
  end

  defp onboarding_warning(employee) do
    if Repo.exists?(
         from o in EmployeeOnboarding,
           where: o.employee_id == ^employee.id and o.status == "berjalan"
       ) do
      %{
        kind: :onboarding,
        title: "Onboarding masih berjalan",
        detail:
          "Batalkan onboarding beralasan di modul onboarding bila karyawan keluar di masa awal.",
        items: []
      }
    end
  end

  @doc """
  Penanda payroll terakhir (§7, bukan hitungan): periode cut-off
  yang mencakup `effective_on`, tanggal gajian periode itu, dan
  status slip karyawan pada periode itu.
  """
  def payroll_marker(%EmployeeOffboarding{} = offboarding) do
    period = period_containing(offboarding.effective_on)

    run =
      Repo.one(
        from r in Run,
          where: r.period_start == ^period.period_start and r.period_end == ^period.period_end
      )

    payslip? =
      run &&
        Repo.exists?(
          from p in Payslip,
            where: p.payroll_run_id == ^run.id and p.employee_id == ^offboarding.employee_id
        )

    status =
      cond do
        is_nil(run) -> :no_run
        run.status == "published" and payslip? -> :published
        run.status == "published" -> :published_without_payslip
        payslip? -> :draft
        true -> :draft_without_payslip
      end

    Map.merge(period, %{run: run, payslip?: !!payslip?, status: status})
  end

  defp period_containing(%Date{} = date) do
    {year, month} =
      if date.day <= 20 do
        {date.year, date.month}
      else
        if date.month == 12, do: {date.year + 1, 1}, else: {date.year, date.month + 1}
      end

    Payroll.period_for_payday(year, month)
  end

  @doc "Masa kerja snapshot hire_date s.d. effective_on (bukan dasar hitungan pesangon)."
  def tenure(%EmployeeOffboarding{snapshot_hire_date: nil}), do: nil

  def tenure(%EmployeeOffboarding{} = offboarding) do
    hire = offboarding.snapshot_hire_date
    effective = offboarding.effective_on

    if Date.compare(effective, hire) == :lt do
      %{years: 0, months: 0, days: 0, text: "kurang dari sehari"}
    else
      years = full_years(hire, effective)
      anchor = add_years(hire, years)
      months = full_months(anchor, effective)
      anchor = add_months(anchor, months)
      days = Date.diff(effective, anchor)

      parts =
        [
          if(years > 0, do: "#{years} tahun"),
          if(months > 0, do: "#{months} bulan"),
          if(days > 0 or (years == 0 and months == 0), do: "#{days} hari")
        ]
        |> Enum.reject(&is_nil/1)

      %{years: years, months: months, days: days, text: Enum.join(parts, " ")}
    end
  end

  defp full_years(hire, effective) do
    years = effective.year - hire.year
    if Date.compare(add_years(hire, years), effective) == :gt, do: years - 1, else: years
  end

  defp full_months(anchor, effective) do
    months = (effective.year - anchor.year) * 12 + (effective.month - anchor.month)
    months = min(months, 11)
    if Date.compare(add_months(anchor, months), effective) == :gt, do: months - 1, else: months
  end

  defp add_years(date, years), do: add_months(date, years * 12)

  defp add_months(date, months) do
    total = date.year * 12 + (date.month - 1) + months
    year = div(total, 12)
    month = rem(total, 12) + 1
    day = min(date.day, Date.days_in_month(Date.new!(year, month, 1)))
    Date.new!(year, month, day)
  end

  ## Baca & progres

  def get_offboarding(id) do
    case parse_id(id) do
      nil -> nil
      int -> EmployeeOffboarding |> Repo.get(int) |> preload_offboarding()
    end
  end

  defp preload_offboarding(nil), do: nil

  defp preload_offboarding(%EmployeeOffboarding{} = offboarding) do
    Repo.preload(
      offboarding,
      [
        :employee,
        :department,
        :position,
        :supervisor,
        :started_by,
        :leave_snapshot_by,
        tasks:
          from(t in Task,
            order_by: [asc: t.sort_order, asc: t.id],
            preload: [:assignee_user, :completed_by, :skipped_by]
          ),
        history:
          from(h in History,
            order_by: [asc: h.inserted_at, asc: h.id],
            preload: [:actor, :task]
          )
      ],
      force: true
    )
  end

  def running_for_employee(employee_id) do
    EmployeeOffboarding
    |> where([o], o.employee_id == ^employee_id and o.status == "berjalan")
    |> Repo.one()
    |> preload_offboarding()
  end

  @doc "Offboarding terakhir karyawan (panel halaman karyawan), atau nil."
  def latest_for_employee(employee_id) do
    EmployeeOffboarding
    |> where([o], o.employee_id == ^employee_id)
    |> order_by([o], desc: o.inserted_at, desc: o.id)
    |> limit(1)
    |> Repo.one()
    |> preload_offboarding()
  end

  @doc """
  Daftar offboarding HR terfilter (§10.1): `:status`,
  `:exit_type`, `:department_id`, `:overdue` (ada tugas lewat
  tenggat), `:effective_soon` (hari terakhir hari ini..+30 hari),
  `:search` (nama snapshot). Setiap entri terdekorasi progres +
  hitungan lewat tenggat + penanda akun belum dinonaktifkan.
  """
  def list_offboardings(opts \\ []) do
    today = Keyword.get(opts, :today, Attendance.jakarta_today())
    actor = Keyword.get(opts, :actor)

    EmployeeOffboarding
    |> filter_status(Keyword.get(opts, :status))
    |> filter_exit_type(Keyword.get(opts, :exit_type))
    |> filter_department(Keyword.get(opts, :department_id))
    |> filter_search(Keyword.get(opts, :search))
    |> order_by([o], desc: o.effective_on, desc: o.id)
    |> limit(500)
    |> Repo.all()
    |> Enum.map(&preload_offboarding/1)
    |> Enum.map(&decorate(&1, today, actor))
    |> filter_overdue(Keyword.get(opts, :overdue, false))
    |> filter_effective_soon(Keyword.get(opts, :effective_soon, false), today)
  end

  defp filter_status(query, status) when status in ~w(berjalan selesai dibatalkan),
    do: where(query, [o], o.status == ^status)

  defp filter_status(query, _status), do: query

  defp filter_exit_type(query, exit_type)
       when exit_type in ~w(resign kontrak_selesai pensiun phk meninggal),
       do: where(query, [o], o.exit_type == ^exit_type)

  defp filter_exit_type(query, _exit_type), do: query

  defp filter_department(query, department_id) when is_integer(department_id),
    do: where(query, [o], o.department_id == ^department_id)

  defp filter_department(query, _department_id), do: query

  defp filter_search(query, search) when is_binary(search) do
    case String.trim(search) do
      "" -> query
      term -> where(query, [o], ilike(o.snapshot_name, ^"%#{sanitize_like(term)}%"))
    end
  end

  defp filter_search(query, _search), do: query

  defp sanitize_like(term), do: String.replace(term, ["%", "_", "\\"], "")

  defp filter_overdue(entries, true), do: Enum.filter(entries, &(&1.overdue_count > 0))
  defp filter_overdue(entries, _false), do: entries

  defp filter_effective_soon(entries, true, today) do
    horizon = Date.add(today, 30)

    Enum.filter(entries, fn entry ->
      effective = entry.offboarding.effective_on
      Date.compare(effective, today) != :lt and Date.compare(effective, horizon) != :gt
    end)
  end

  defp filter_effective_soon(entries, _false, _today), do: entries

  @doc """
  Dekorasi offboarding untuk layar/laporan: keadaan tiap tugas
  (tugas otomatis dihitung dari data nyata), progres persen
  bulat (selesai + dilewati / total), jumlah lewat tenggat
  terhadap `today` Jakarta, dan apakah tugas akun belum
  dinonaktifkan sudah lewat tenggat (risiko keamanan §9).
  `actor` pemegang view/manage (atau nil untuk sistem/laporan)
  melihat semua tugas; atasan/karyawan/penunjuk tidak melihat
  tugas sensitif dan progresnya dihitung dari tugas terlihat.
  """
  def decorate(
        %EmployeeOffboarding{} = offboarding,
        today \\ Attendance.jakarta_today(),
        actor \\ nil
      ) do
    offboarding = ensure_tasks(offboarding)
    see_sensitive? = is_nil(actor) or can_view?(actor)

    task_entries =
      offboarding.tasks
      |> Enum.reject(&(&1.sensitive and not see_sensitive?))
      |> Enum.map(fn task ->
        state = task_state(task, offboarding, today)

        %{
          task: task,
          status: state.status,
          auto: Task.auto?(task),
          marker: state.marker,
          detail: detail_text(state),
          overdue:
            offboarding.status == "berjalan" and state.status == "belum" and
              Date.compare(task.due_on, today) == :lt
        }
      end)

    total = length(task_entries)
    done = Enum.count(task_entries, &(&1.status in ["selesai", "dilewati"]))

    %{
      offboarding: offboarding,
      tasks: task_entries,
      total: total,
      done: done,
      progress_percent: if(total == 0, do: 0, else: round(done * 100 / total)),
      overdue_count: Enum.count(task_entries, & &1.overdue),
      account_overdue?:
        Enum.any?(task_entries, &(&1.overdue and &1.task.kind == "account_deactivated"))
    }
  end

  defp ensure_tasks(%EmployeeOffboarding{tasks: tasks} = offboarding) when is_list(tasks),
    do: offboarding

  defp ensure_tasks(%EmployeeOffboarding{} = offboarding),
    do: preload_offboarding(offboarding)

  @doc """
  Offboarding berjalan milik karyawan (Offboarding Saya),
  terdekorasi tanpa tugas sensitif, atau nil bila tidak ada /
  tidak dikabari / meninggal.
  """
  def my_offboarding(employee_id, actor \\ nil, today \\ Attendance.jakarta_today()) do
    case running_for_employee(employee_id) do
      %EmployeeOffboarding{notify_employee: true, exit_type: exit_type} = offboarding
      when exit_type != "meninggal" ->
        decorate(offboarding, today, actor)

      _ ->
        nil
    end
  end

  @doc "Offboarding berjalan bawahan snapshot atasan (Offboarding Bawahan), terdekorasi."
  def subordinate_offboardings(
        supervisor_employee_id,
        actor \\ nil,
        today \\ Attendance.jakarta_today()
      ) do
    EmployeeOffboarding
    |> where([o], o.supervisor_id == ^supervisor_employee_id and o.status == "berjalan")
    |> order_by([o], asc: o.effective_on, asc: o.id)
    |> Repo.all()
    |> Enum.map(&preload_offboarding/1)
    |> Enum.map(&decorate(&1, today, actor))
  end

  @doc "Tugas berjalan non-sensitif yang ditunjuk ke akun ini, beserta offboardingnya."
  def assigned_tasks(user_id, actor \\ nil, today \\ Attendance.jakarta_today()) do
    Repo.all(
      from t in Task,
        join: o in EmployeeOffboarding,
        on: o.id == t.offboarding_id,
        where:
          t.assignee_user_id == ^user_id and o.status == "berjalan" and
            t.sensitive == false,
        order_by: [asc: t.due_on, asc: t.id],
        preload: [:assignee_user]
    )
    |> Enum.map(fn task ->
      offboarding = get_offboarding(task.offboarding_id)
      entry = decorate(offboarding, today, actor)
      task_entry = Enum.find(entry.tasks, &(&1.task.id == task.id))
      %{offboarding: offboarding, task_entry: task_entry}
    end)
    |> Enum.reject(&is_nil(&1.task_entry))
  end

  ## Tugas otomatis dari data nyata (§6)

  @doc """
  Keadaan satu tugas saat dibaca: `%{status, marker, detail}`.
  Manual dari kolom tersimpan; otomatis dihitung dari data nyata
  (dilewati beralasan tetap dilewati). Marker
  `:previously_fulfilled` bila pernah terpenuhi dan data
  pendukungnya kini hilang.
  """
  def task_state(%Task{status: "dilewati"}, _offboarding, _today) do
    %{status: "dilewati", marker: nil, detail: %{}}
  end

  def task_state(%Task{kind: "manual"} = task, _offboarding, _today) do
    %{status: task.status, marker: nil, detail: %{}}
  end

  def task_state(%Task{} = task, %EmployeeOffboarding{} = offboarding, today) do
    auto = auto_state(task, offboarding, today)

    cond do
      auto.satisfied ->
        %{status: "selesai", marker: nil, detail: auto.detail}

      not is_nil(task.auto_completed_at) ->
        %{status: "belum", marker: :previously_fulfilled, detail: auto.detail}

      true ->
        %{status: "belum", marker: nil, detail: auto.detail}
    end
  end

  defp auto_state(%Task{kind: "account_deactivated"}, offboarding, _today) do
    employee = offboarding_employee(offboarding)

    user =
      employee.user_id &&
        Repo.one(
          from u in User,
            where: u.id == ^employee.user_id,
            select: %{status: u.status}
        )

    satisfied = is_nil(user) or user.status in ["nonaktif", "ditolak"]
    %{satisfied: satisfied, detail: %{account: user}}
  end

  defp auto_state(%Task{kind: "employee_deactivated"}, offboarding, _today) do
    employee = offboarding_employee(offboarding)
    %{satisfied: employee.active == false, detail: %{employee_active: employee.active}}
  end

  defp auto_state(%Task{kind: "shift_ended"}, offboarding, _today) do
    effective_on = offboarding.effective_on

    open? =
      Repo.exists?(
        from a in ShiftAssignment,
          where:
            a.employee_id == ^offboarding.employee_id and
              (is_nil(a.effective_until) or a.effective_until > ^effective_on)
      )

    %{satisfied: not open?, detail: %{shift_open: open?}}
  end

  defp auto_state(%Task{kind: "leave_balance_recorded"}, offboarding, _today) do
    %{
      satisfied: not is_nil(offboarding.leave_snapshot_at),
      detail: %{leave_snapshot_at: offboarding.leave_snapshot_at}
    }
  end

  defp auto_state(%Task{kind: "final_payslip_published"}, offboarding, _today) do
    marker = payroll_marker(offboarding)

    %{
      satisfied: marker.status == :published,
      detail: %{payroll_status: marker.status, payday_date: marker.payday_date}
    }
  end

  defp auto_state(%Task{kind: "paklaring_archived"}, offboarding, _today) do
    archived? =
      Repo.exists?(
        from d in EmployeeDocument,
          where:
            d.employee_id == ^offboarding.employee_id and d.kind == "paklaring" and
              d.is_current == true and is_nil(d.deleted_at)
      )

    %{satisfied: archived?, detail: %{paklaring_archived: archived?}}
  end

  defp offboarding_employee(%EmployeeOffboarding{employee: %Employee{} = employee}),
    do: employee

  defp offboarding_employee(%EmployeeOffboarding{employee_id: employee_id}),
    do: Repo.get!(Employee, employee_id)

  defp detail_text(%{detail: %{account: nil}}),
    do: "Karyawan tidak terhubung akun HRIS."

  defp detail_text(%{detail: %{account: %{status: status}}})
       when status in ["nonaktif", "ditolak"],
       do: "Akun sudah dinonaktifkan."

  defp detail_text(%{detail: %{account: %{status: "menunggu_persetujuan"}}}),
    do: "Akun masih menunggu persetujuan System Admin."

  defp detail_text(%{detail: %{account: _account}}), do: "Akun masih aktif."

  defp detail_text(%{detail: %{employee_active: false}}),
    do: "Data karyawan sudah dinonaktifkan."

  defp detail_text(%{detail: %{employee_active: true}}),
    do: "Data karyawan masih aktif."

  defp detail_text(%{detail: %{shift_open: false}}),
    do: "Tidak ada penugasan shift sesudah hari terakhir."

  defp detail_text(%{detail: %{shift_open: true}}),
    do: "Masih ada penugasan shift sesudah hari terakhir."

  defp detail_text(%{detail: %{leave_snapshot_at: nil}}),
    do: "Snapshot sisa cuti belum dicatat HR."

  defp detail_text(%{detail: %{leave_snapshot_at: %DateTime{}}}),
    do: "Snapshot sisa cuti sudah dicatat HR."

  defp detail_text(%{detail: %{payroll_status: :published}}),
    do: "Slip periode hari terakhir sudah terbit."

  defp detail_text(%{detail: %{payroll_status: :published_without_payslip}}),
    do: "Run periode hari terakhir terbit tanpa slip karyawan ini."

  defp detail_text(%{detail: %{payroll_status: status, payday_date: payday}})
       when status in [:draft, :draft_without_payslip],
       do: "Slip terakhir masih draf; gajian periode ini #{format_date(payday)}."

  defp detail_text(%{detail: %{payroll_status: :no_run, payday_date: payday}}),
    do: "Run periode hari terakhir belum ada; gajian periode ini #{format_date(payday)}."

  defp detail_text(%{detail: %{paklaring_archived: true}}),
    do: "Paklaring sudah terarsip di dokumen karyawan."

  defp detail_text(%{detail: %{paklaring_archived: false}}),
    do: "Paklaring belum terarsip di dokumen karyawan."

  defp detail_text(_state), do: nil

  @doc "Penanda tampil tugas otomatis (atau nil)."
  def marker_label(:previously_fulfilled), do: "Pernah terpenuhi, data pendukung hilang"
  def marker_label(_marker), do: nil

  ## Aksi tugas & offboarding (§5.3-§5.4)

  @doc """
  Centang selesai tugas manual oleh penanggung jawabnya, catatan
  opsional. Tugas otomatis ditolak `{:error, :auto_task}`;
  tugas sensitif hanya manage (catatan exit interview/penyelesaian
  hak hanya tampil ke manage).
  """
  def complete_task(actor, task_id, note \\ nil) do
    Notifications.transact(fn ->
      with {:ok, offboarding, task} <- lock_task(task_id),
           :ok <- ensure_running(offboarding),
           :ok <- ensure_manual(task),
           :ok <- ensure_can_complete(actor, offboarding, task),
           :ok <- ensure_task_open(task, offboarding) do
        {:ok, task} =
          task
          |> Task.changeset(%{
            status: "selesai",
            completed_at: Attendance.utc_now(),
            completed_by_id: actor.id,
            completion_note: trim_or_nil(note)
          })
          |> Repo.update()

        history =
          insert_history!(offboarding, task, actor, "tugas_selesai", "belum", "selesai",
            detail: task.title
          )

        notify_task_completed(offboarding, task, actor, history)
        maybe_complete_offboarding(offboarding, actor)
        {:ok, Repo.preload(task, [:assignee_user, :completed_by])}
      end
    end)
  end

  @doc "Lewati tugas (manual/otomatis) hanya HR, wajib alasan."
  def skip_task(actor, task_id, reason) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, offboarding, task} <- lock_task(task_id),
           :ok <- ensure_running(offboarding),
           :ok <- ensure_reason(reason),
           :ok <- ensure_task_open(task, offboarding) do
        {:ok, task} =
          task
          |> Task.changeset(%{
            status: "dilewati",
            skipped_at: Attendance.utc_now(),
            skipped_by_id: actor.id,
            skipped_reason: String.trim(reason)
          })
          |> Repo.update()

        history =
          insert_history!(offboarding, task, actor, "tugas_dilewati", "belum", "dilewati",
            detail: task.title,
            reason: String.trim(reason)
          )

        notify_task_skipped_or_reopened(offboarding, task, actor, history, :skipped)
        maybe_complete_offboarding(offboarding, actor)
        {:ok, Repo.preload(task, [:assignee_user, :skipped_by])}
      end
    end)
  end

  @doc """
  Buka kembali tugas selesai/dilewati beralasan: HR atau
  penanggung jawab yang mencentang (dilewati + sensitif hanya
  HR). Offboarding yang sudah selesai ikut kembali berjalan.
  """
  def reopen_task(actor, task_id, reason) do
    Notifications.transact(fn ->
      with {:ok, offboarding, task} <- lock_task(task_id),
           :ok <- ensure_not_cancelled(offboarding),
           :ok <- ensure_reason(reason),
           :ok <- ensure_can_reopen(actor, offboarding, task) do
        from_status = task_state(task, offboarding, Attendance.jakarta_today()).status

        {:ok, task} =
          task
          |> Task.changeset(%{
            status: "belum",
            completed_at: nil,
            completed_by_id: nil,
            completion_note: nil,
            skipped_at: nil,
            skipped_by_id: nil,
            skipped_reason: nil
          })
          |> Repo.update()

        history =
          insert_history!(
            offboarding,
            task,
            actor,
            "tugas_dibuka_kembali",
            from_status,
            "belum",
            detail: task.title,
            reason: String.trim(reason)
          )

        offboarding = reopen_offboarding_if_completed(offboarding, actor, reason)
        notify_task_skipped_or_reopened(offboarding, task, actor, history, :reopened)
        {:ok, Repo.preload(task, [:assignee_user])}
      end
    end)
  end

  @doc """
  Tunjuk akun spesifik ke tugas oleh HR; `user_id` nil melepas
  penunjuk. Tugas sensitif hanya boleh ditunjuk ke pemegang
  `offboarding.manage`.
  """
  def assign_task_user(actor, task_id, user_id) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, offboarding, task} <- lock_task(task_id),
           :ok <- ensure_running(offboarding),
           {:ok, assignee} <- fetch_assignable_user(user_id),
           :ok <- ensure_assignable(task, assignee) do
        {:ok, task} =
          task
          |> Task.changeset(%{assignee_user_id: assignee && assignee.id})
          |> Repo.update()

        insert_history!(offboarding, task, actor, "penunjuk_diubah", nil, nil,
          detail:
            if(assignee,
              do: "#{task.title} ditunjuk ke #{assignee.email}",
              else: "Penunjuk #{task.title} dilepas"
            )
        )

        if assignee && assignee.id != actor.id do
          Notifications.notify([assignee.id], %{
            event_type: "offboarding_task_reminder",
            category: "offboarding",
            title: "Anda ditunjuk tugas proses keluar karyawan",
            body:
              "Anda ditunjuk untuk tugas \"#{task.title}\" proses keluar " <>
                "#{offboarding.snapshot_name}, tenggat #{format_date(task.due_on)}.",
            email_body:
              "Anda ditunjuk untuk satu tugas proses keluar karyawan, " <>
                "tenggat #{format_date(task.due_on)}. Buka HRIS untuk rinciannya.",
            path: "/hr/offboarding/#{offboarding.id}",
            entity_type: "offboarding_task",
            entity_id: task.id,
            dedupe_key: "offboarding_assigned:#{task.id}:#{assignee.id}:#{task.updated_at}"
          })
        end

        {:ok, Repo.preload(task, [:assignee_user])}
      end
    end)
  end

  defp ensure_assignable(%Task{sensitive: true}, %User{} = assignee) do
    if can_manage?(assignee), do: :ok, else: {:error, :sensitive_task}
  end

  defp ensure_assignable(_task, _assignee), do: :ok

  @doc """
  Batalkan offboarding manual HR beralasan (batal resign,
  keputusan berubah). Tidak mengaktifkan kembali akun/karyawan
  yang sudah dinonaktifkan; pengaktifan kembali tindakan HR
  terpisah di Setting/data karyawan.
  """
  def cancel_offboarding(actor, offboarding_id, reason) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, offboarding} <- lock_offboarding(offboarding_id),
           :ok <- ensure_running(offboarding),
           :ok <- ensure_reason(reason) do
        {:ok, offboarding} =
          offboarding
          |> EmployeeOffboarding.changeset(%{
            status: "dibatalkan",
            cancelled_at: Attendance.utc_now(),
            cancelled_by_id: actor.id,
            cancelled_reason: String.trim(reason)
          })
          |> Repo.update()

        history =
          insert_history!(offboarding, nil, actor, "dibatalkan", "berjalan", "dibatalkan",
            reason: String.trim(reason)
          )

        notify_cancelled(offboarding, actor, history)
        {:ok, preload_offboarding(offboarding)}
      end
    end)
  end

  @doc "Tandai selesai manual HR beralasan bila sisa tugas tidak relevan."
  def complete_offboarding_manual(actor, offboarding_id, reason) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, offboarding} <- lock_offboarding(offboarding_id),
           :ok <- ensure_running(offboarding),
           :ok <- ensure_reason(reason) do
        {:ok, offboarding} =
          offboarding
          |> EmployeeOffboarding.changeset(%{
            status: "selesai",
            completed_at: Attendance.utc_now(),
            completed_by_id: actor.id,
            completed_reason: String.trim(reason)
          })
          |> Repo.update()

        history =
          insert_history!(offboarding, nil, actor, "selesai_manual", "berjalan", "selesai",
            reason: String.trim(reason)
          )

        notify_completed(offboarding, actor, history)
        {:ok, preload_offboarding(offboarding)}
      end
    end)
  end

  @doc """
  Ubah jenis keluar oleh HR manage beralasan (§3.1, tercatat
  riwayat tanpa nilai jenis di detail). Tugas snapshot tidak
  disaring ulang; berubah ke meninggal mematikan kabar karyawan.
  """
  def change_exit_type(actor, offboarding_id, exit_type, reason) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, offboarding} <- lock_offboarding(offboarding_id),
           :ok <- ensure_running(offboarding),
           :ok <- ensure_reason(reason),
           {:ok, exit_type} <- parse_exit_type(exit_type) do
        if exit_type == offboarding.exit_type do
          {:ok, offboarding}
        else
          {:ok, offboarding} =
            offboarding
            |> EmployeeOffboarding.changeset(%{
              exit_type: exit_type,
              notify_employee: exit_type != "meninggal" and offboarding.notify_employee
            })
            |> Repo.update()

          insert_history!(offboarding, nil, actor, "jenis_diubah", nil, nil,
            reason: String.trim(reason)
          )

          {:ok, preload_offboarding(offboarding)}
        end
      end
    end)
  end

  @doc """
  Ubah rincian alasan + kabar karyawan oleh HR manage. Rincian
  hanya tersimpan untuk manage; meninggal tidak pernah dikabari.
  """
  def update_details(actor, offboarding_id, attrs) do
    attrs = stringify_keys(attrs)

    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, offboarding} <- lock_offboarding(offboarding_id),
           :ok <- ensure_running(offboarding) do
        notify_employee =
          offboarding.exit_type != "meninggal" and
            parse_boolean(attrs["notify_employee"], offboarding.notify_employee)

        {:ok, offboarding} =
          offboarding
          |> EmployeeOffboarding.changeset(%{
            exit_reason_detail: trim_or_nil(attrs["exit_reason_detail"]),
            notify_employee: notify_employee
          })
          |> Repo.update()

        insert_history!(offboarding, nil, actor, "rincian_diubah", nil, nil)
        {:ok, preload_offboarding(offboarding)}
      end
    end)
  end

  ## Tindakan HR dari detail (§5.3, §6)

  @doc """
  Nonaktifkan akun karyawan dari detail offboarding lewat jalur
  Setting (token sesi terhapus, guard akun sendiri + System
  Admin terakhir). Sesudah `effective_on` tanpa alasan; pada/
  sebelum hari terakhir wajib alasan. `today` bisa disuntik
  untuk test.
  """
  def deactivate_account(
        actor,
        offboarding_id,
        reason \\ nil,
        today \\ Attendance.jakarta_today()
      ) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, offboarding} <- lock_offboarding(offboarding_id),
           :ok <- ensure_running(offboarding),
           :ok <- ensure_early_reason(offboarding, reason, today),
           {:ok, user} <- fetch_employee_account(offboarding) do
        case Setting.deactivate_user_for_offboarding(actor, user) do
          {:ok, _user, _tokens} ->
            history =
              insert_history!(offboarding, nil, actor, "akun_dinonaktifkan", nil, nil,
                reason: trim_or_nil(reason)
              )

            notify_deactivated(offboarding, actor, history, :account)
            maybe_complete_offboarding(offboarding, actor)
            {:ok, preload_offboarding(offboarding)}

          {:error, _} = error ->
            error
        end
      end
    end)
  end

  @doc """
  Nonaktifkan data karyawan (`employees.active = false`) dari
  detail offboarding; aturan tanggal/alasan sama dengan akun.
  Urutan aman §7: slip terakhir terbit dulu.
  """
  def deactivate_employee(
        actor,
        offboarding_id,
        reason \\ nil,
        today \\ Attendance.jakarta_today()
      ) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, offboarding} <- lock_offboarding(offboarding_id),
           :ok <- ensure_running(offboarding),
           :ok <- ensure_early_reason(offboarding, reason, today) do
        employee = Repo.get!(Employee, offboarding.employee_id)

        if employee.active do
          {:ok, _employee} =
            employee
            |> Employee.changeset(%{active: false})
            |> Repo.update()

          history =
            insert_history!(offboarding, nil, actor, "karyawan_dinonaktifkan", nil, nil,
              reason: trim_or_nil(reason)
            )

          notify_deactivated(offboarding, actor, history, :employee)
          maybe_complete_offboarding(offboarding, actor)
          {:ok, preload_offboarding(offboarding)}
        else
          {:error, :already_inactive}
        end
      end
    end)
  end

  @doc """
  Tutup penugasan shift pada hari terakhir (§6.1): penugasan
  terbuka yang sudah mulai ditutup `effective_until =
  effective_on`; penugasan yang baru mulai sesudah hari terakhir
  dihapus (jadwal masa depan batal). Riwayat jadwal lama tetap
  terbaca.
  """
  def close_shift_assignments(actor, offboarding_id) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, offboarding} <- lock_offboarding(offboarding_id),
           :ok <- ensure_running(offboarding) do
        effective_on = offboarding.effective_on

        {closed, _} =
          Repo.update_all(
            from(a in ShiftAssignment,
              where:
                a.employee_id == ^offboarding.employee_id and
                  a.effective_from <= ^effective_on and
                  (is_nil(a.effective_until) or a.effective_until > ^effective_on)
            ),
            set: [effective_until: effective_on, updated_at: Attendance.utc_now()]
          )

        {removed_future, _} =
          Repo.delete_all(
            from a in ShiftAssignment,
              where:
                a.employee_id == ^offboarding.employee_id and
                  a.effective_from > ^effective_on
          )

        insert_history!(offboarding, nil, actor, "shift_ditutup", nil, nil,
          detail:
            "#{closed} penugasan ditutup pada hari terakhir, " <>
              "#{removed_future} penugasan masa depan dihapus"
        )

        maybe_complete_offboarding(offboarding, actor)
        {:ok, %{closed: closed, removed_future: removed_future}}
      end
    end)
  end

  @doc """
  Catat snapshot sisa cuti tahun `effective_on` (§6.2) dari
  `Leave.balance_summary/2`. Snapshot tidak berubah walau saldo
  berubah sesudahnya; pencatatan ulang wajib alasan. Harian
  berpenanda TBD tanpa angka (OI-09).
  """
  def record_leave_balance(actor, offboarding_id, reason \\ nil) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, offboarding} <- lock_offboarding(offboarding_id),
           :ok <- ensure_running(offboarding),
           :ok <- ensure_rerecord_reason(offboarding, reason) do
        employee = Repo.get!(Employee, offboarding.employee_id)

        snapshot =
          if employee.status == "harian" do
            %{
              leave_snapshot_year: offboarding.effective_on.year,
              leave_entitlement_days: nil,
              leave_carryover_days: nil,
              leave_carryover_expires_on: nil,
              leave_used_days: nil,
              leave_remaining_days: nil,
              leave_daily_tbd: true
            }
          else
            {:ok, summary} = Leave.balance_summary(employee, offboarding.effective_on)
            balance = summary.balance

            %{
              leave_snapshot_year: summary.year,
              leave_entitlement_days: summary.entitlement_days,
              leave_carryover_days: summary.carryover_days,
              leave_carryover_expires_on: summary.carryover_expires_on,
              leave_used_days: balance.carryover_used_days + balance.used_days,
              leave_remaining_days: summary.total_remaining,
              leave_daily_tbd: false
            }
          end

        {:ok, offboarding} =
          offboarding
          |> EmployeeOffboarding.changeset(
            Map.merge(snapshot, %{
              leave_snapshot_at: Attendance.utc_now(),
              leave_snapshot_by_id: actor.id
            })
          )
          |> Repo.update()

        insert_history!(offboarding, nil, actor, "cuti_dicatat", nil, nil,
          reason: trim_or_nil(reason)
        )

        maybe_complete_offboarding(offboarding, actor)
        {:ok, preload_offboarding(offboarding)}
      end
    end)
  end

  defp ensure_rerecord_reason(%EmployeeOffboarding{leave_snapshot_at: nil}, _reason),
    do: :ok

  defp ensure_rerecord_reason(_offboarding, reason), do: ensure_reason(reason)

  defp ensure_early_reason(offboarding, reason, today) do
    if Date.compare(today, offboarding.effective_on) == :gt do
      :ok
    else
      case ensure_reason(reason) do
        :ok -> :ok
        _ -> {:error, :early_reason_required}
      end
    end
  end

  defp fetch_employee_account(offboarding) do
    employee = Repo.get!(Employee, offboarding.employee_id)

    cond do
      is_nil(employee.user_id) ->
        {:error, :no_account}

      true ->
        user = Repo.get!(User, employee.user_id)

        if user.status in ["nonaktif", "ditolak"] do
          {:error, :already_inactive}
        else
          {:ok, user}
        end
    end
  end

  # Selesai otomatis saat semua tugas tuntas (termasuk tugas
  # otomatis dari data nyata dan tugas sensitif).
  defp maybe_complete_offboarding(
         %EmployeeOffboarding{status: "berjalan"} = offboarding,
         actor
       ) do
    offboarding = preload_offboarding(offboarding)
    entry = decorate(offboarding, Attendance.jakarta_today(), nil)

    if entry.total > 0 and entry.done == entry.total do
      {:ok, offboarding} =
        offboarding
        |> EmployeeOffboarding.changeset(%{
          status: "selesai",
          completed_at: Attendance.utc_now(),
          completed_by_id: actor && actor.id,
          completed_reason: nil
        })
        |> Repo.update()

      history = insert_history!(offboarding, nil, actor, "selesai", "berjalan", "selesai")
      notify_completed(offboarding, actor, history)
      offboarding
    else
      offboarding
    end
  end

  defp maybe_complete_offboarding(offboarding, _actor), do: offboarding

  defp reopen_offboarding_if_completed(
         %EmployeeOffboarding{status: "selesai"} = offboarding,
         actor,
         reason
       ) do
    {:ok, offboarding} =
      offboarding
      |> EmployeeOffboarding.changeset(%{
        status: "berjalan",
        completed_at: nil,
        completed_by_id: nil,
        completed_reason: nil
      })
      |> Repo.update()

    insert_history!(offboarding, nil, actor, "dibuka_kembali", "selesai", "berjalan",
      reason: String.trim(reason)
    )

    offboarding
  end

  defp reopen_offboarding_if_completed(offboarding, _actor, _reason), do: offboarding

  defp lock_offboarding(offboarding_id) do
    case parse_id(offboarding_id) do
      nil ->
        {:error, :not_found}

      int ->
        case Repo.one(from o in EmployeeOffboarding, where: o.id == ^int, lock: "FOR UPDATE") do
          nil -> {:error, :not_found}
          offboarding -> {:ok, preload_offboarding(offboarding)}
        end
    end
  end

  defp lock_task(task_id) do
    case parse_id(task_id) do
      nil ->
        {:error, :not_found}

      int ->
        task = Repo.one(from t in Task, where: t.id == ^int, lock: "FOR UPDATE")

        if task do
          {:ok, offboarding} = lock_offboarding(task.offboarding_id)
          {:ok, offboarding, task}
        else
          {:error, :not_found}
        end
    end
  end

  defp ensure_running(%EmployeeOffboarding{status: "berjalan"}), do: :ok
  defp ensure_running(_offboarding), do: {:error, :not_running}

  defp ensure_not_cancelled(%EmployeeOffboarding{status: "dibatalkan"}),
    do: {:error, :not_running}

  defp ensure_not_cancelled(_offboarding), do: :ok

  defp ensure_manual(%Task{kind: "manual"}), do: :ok
  defp ensure_manual(_task), do: {:error, :auto_task}

  defp ensure_can_complete(actor, offboarding, task) do
    if can_complete_task?(actor, offboarding, task),
      do: :ok,
      else: {:error, :unauthorized}
  end

  defp ensure_task_open(task, offboarding) do
    if task_state(task, offboarding, Attendance.jakarta_today()).status == "belum",
      do: :ok,
      else: {:error, :task_not_open}
  end

  defp ensure_can_reopen(actor, offboarding, task) do
    state = task_state(task, offboarding, Attendance.jakarta_today())

    cond do
      state.status == "belum" ->
        {:error, :task_not_open}

      Task.auto?(task) and task.status != "dilewati" ->
        {:error, :auto_task}

      task.sensitive or task.status == "dilewati" ->
        if can_manage?(actor), do: :ok, else: {:error, :unauthorized}

      can_manage?(actor) or task.completed_by_id == (actor && actor.id) or
          can_complete_task?(actor, offboarding, task) ->
        :ok

      true ->
        {:error, :unauthorized}
    end
  end

  defp ensure_reason(reason) do
    if is_binary(reason) and String.trim(reason) != "",
      do: :ok,
      else: {:error, :reason_required}
  end

  defp fetch_assignable_user(nil), do: {:ok, nil}
  defp fetch_assignable_user(""), do: {:ok, nil}

  defp fetch_assignable_user(user_id) do
    case parse_id(user_id) do
      nil ->
        {:error, :user_not_found}

      int ->
        case Repo.one(from u in User, where: u.id == ^int and u.status == "aktif") do
          nil -> {:error, :user_not_found}
          user -> {:ok, user}
        end
    end
  end

  @doc "Pilihan akun aktif untuk penunjuk tugas: `{email, id}`."
  def assignable_user_options do
    Repo.all(
      from u in User,
        where: u.status == "aktif",
        order_by: [asc: u.email],
        select: {u.email, u.id}
    )
  end

  defp insert_history!(offboarding, task, actor, action, from_status, to_status, opts \\ []) do
    {:ok, history} =
      %History{}
      |> History.changeset(%{
        offboarding_id: offboarding.id,
        task_id: task && task.id,
        actor_id: actor && actor.id,
        action: action,
        from_status: from_status,
        to_status: to_status,
        detail: Keyword.get(opts, :detail),
        reason: Keyword.get(opts, :reason)
      })
      |> Repo.insert()

    history
  end

  ## Notifikasi kategori offboarding (§9, netral)

  defp hr_path(offboarding), do: "/hr/offboarding/#{offboarding.id}"

  defp supervisor_user_id(%EmployeeOffboarding{supervisor_id: nil}), do: nil

  defp supervisor_user_id(%EmployeeOffboarding{supervisor_id: supervisor_id}),
    do: Notifications.active_user_id_for_employee(supervisor_id)

  defp employee_user_id(%EmployeeOffboarding{employee_id: employee_id}),
    do: Notifications.active_user_id_for_employee(employee_id)

  # Karyawan hanya dikabari bila notify_employee menyala dan
  # bukan meninggal (OI-46), di semua peristiwa termasuk
  # pengingat tugasnya.
  defp notified_employee_user_id(offboarding) do
    if offboarding.notify_employee and offboarding.exit_type != "meninggal" do
      employee_user_id(offboarding)
    end
  end

  defp hr_manage_ids do
    "offboarding.manage"
    |> Authorization.users_with_permission()
    |> Enum.map(& &1.id)
  end

  defp party_groups(offboarding) do
    [
      {hr_manage_ids(), hr_path(offboarding)},
      {List.wrap(supervisor_user_id(offboarding)), "/atasan/offboarding"},
      {List.wrap(notified_employee_user_id(offboarding)), "/offboarding-saya"}
    ]
  end

  defp responsible_groups(offboarding, task) do
    base =
      cond do
        task.sensitive ->
          [{hr_manage_ids(), hr_path(offboarding)}]

        task.assignee_kind in ["hr", "label"] ->
          [{hr_manage_ids(), hr_path(offboarding)}]

        task.assignee_kind == "atasan" ->
          case supervisor_user_id(offboarding) do
            nil -> [{hr_manage_ids(), hr_path(offboarding)}]
            user_id -> [{[user_id], "/atasan/offboarding"}]
          end

        task.assignee_kind == "karyawan" ->
          [{List.wrap(notified_employee_user_id(offboarding)), "/offboarding-saya"}]

        true ->
          [{hr_manage_ids(), hr_path(offboarding)}]
      end

    if task.assignee_user_id do
      base ++ [{[task.assignee_user_id], hr_path(offboarding)}]
    else
      base
    end
  end

  defp notify_groups(groups, attrs, exclude_user_id) do
    results =
      Enum.map(groups, fn {user_ids, path} ->
        ids = Enum.reject(user_ids, &(&1 == exclude_user_id))
        {:ok, result} = Notifications.notify(ids, Map.put(attrs, :path, path))
        Map.put(result, :skipped_without_account, 0)
      end)

    Notifications.merge_results(results)
  end

  # Isi in-app boleh memuat nama (HR/atasan/karyawan sendiri);
  # email_body selalu netral tanpa nama/jenis/alasan.
  defp base_attrs(event_type, title, body, email_body, entity_type, entity_id, dedupe_key) do
    %{
      event_type: event_type,
      category: "offboarding",
      title: title,
      body: body,
      email_body: email_body,
      entity_type: entity_type,
      entity_id: entity_id,
      dedupe_key: dedupe_key
    }
  end

  defp notify_started(offboarding, actor, _history) do
    attrs =
      base_attrs(
        "offboarding_started",
        "Proses keluar karyawan dimulai",
        "Proses keluar #{offboarding.snapshot_name} dimulai, hari kerja terakhir " <>
          "#{format_date(offboarding.effective_on)}. Lihat checklist-nya di HRIS.",
        "Proses keluar karyawan dimulai, hari kerja terakhir " <>
          "#{format_date(offboarding.effective_on)}. Buka HRIS untuk checklist-nya.",
        "employee_offboarding",
        offboarding.id,
        "offboarding_started:#{offboarding.id}"
      )

    notify_groups(party_groups(offboarding), attrs, actor && actor.id)
  end

  defp notify_completed(offboarding, actor, history) do
    attrs =
      base_attrs(
        "offboarding_completed",
        "Proses keluar karyawan selesai",
        "Proses keluar #{offboarding.snapshot_name} sudah selesai. " <>
          "Terima kasih atas kerja samanya.",
        "Proses keluar karyawan sudah selesai. Buka HRIS untuk rinciannya.",
        "employee_offboarding",
        offboarding.id,
        "offboarding_completed:#{offboarding.id}:#{history.id}"
      )

    notify_groups(party_groups(offboarding), attrs, actor && actor.id)
  end

  defp notify_cancelled(offboarding, actor, history) do
    attrs =
      base_attrs(
        "offboarding_cancelled",
        "Proses keluar karyawan dibatalkan",
        "Proses keluar #{offboarding.snapshot_name} dibatalkan oleh HR. " <>
          "Hubungi HR untuk keterangan lebih lanjut.",
        "Proses keluar karyawan dibatalkan oleh HR. Hubungi HR untuk keterangan lebih lanjut.",
        "employee_offboarding",
        offboarding.id,
        "offboarding_cancelled:#{offboarding.id}:#{history.id}"
      )

    groups = [
      {List.wrap(supervisor_user_id(offboarding)), "/atasan/offboarding"},
      {List.wrap(notified_employee_user_id(offboarding)), "/offboarding-saya"}
    ]

    notify_groups(groups, attrs, actor && actor.id)
  end

  # Tugas manual selesai -> HR bila bukan HR yang mencentang (§9).
  defp notify_task_completed(offboarding, task, actor, history) do
    if can_manage?(actor) do
      %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
    else
      attrs =
        base_attrs(
          "offboarding_task_completed",
          "Tugas proses keluar selesai",
          "Tugas \"#{task.title}\" proses keluar #{offboarding.snapshot_name} sudah selesai.",
          "Satu tugas proses keluar karyawan sudah selesai. Buka HRIS untuk rinciannya.",
          "offboarding_task",
          task.id,
          "offboarding_task_completed:#{task.id}:#{history.id}"
        )

      notify_groups([{hr_manage_ids(), hr_path(offboarding)}], attrs, actor.id)
    end
  end

  # Dilewati/dibuka kembali -> penanggung jawab + atasan, tanpa
  # alasan di kabar/email; tugas sensitif hanya HR.
  defp notify_task_skipped_or_reopened(offboarding, task, actor, history, kind) do
    {event_type, title, verb} =
      case kind do
        :skipped ->
          {"offboarding_task_skipped", "Tugas proses keluar dilewati", "dilewati"}

        :reopened ->
          {"offboarding_task_reopened", "Tugas proses keluar dibuka kembali", "dibuka kembali"}
      end

    attrs =
      base_attrs(
        event_type,
        title,
        "Tugas \"#{task.title}\" proses keluar #{offboarding.snapshot_name} #{verb} oleh HR. " <>
          "Lihat checklist di HRIS untuk rinciannya.",
        "Satu tugas proses keluar karyawan #{verb} oleh HR. Buka HRIS untuk rinciannya.",
        "offboarding_task",
        task.id,
        "#{event_type}:#{task.id}:#{history.id}"
      )

    groups =
      if task.sensitive do
        responsible_groups(offboarding, task)
      else
        responsible_groups(offboarding, task) ++
          [{List.wrap(supervisor_user_id(offboarding)), "/atasan/offboarding"}]
      end

    notify_groups(groups, attrs, actor && actor.id)
  end

  defp notify_auto_completed(offboarding, task) do
    attrs =
      base_attrs(
        "offboarding_auto_task_completed",
        "Tugas proses keluar terpenuhi",
        "Tugas \"#{task.title}\" proses keluar #{offboarding.snapshot_name} " <>
          "sudah terpenuhi berdasarkan data HRIS.",
        "Satu tugas proses keluar karyawan sudah terpenuhi berdasarkan data HRIS.",
        "offboarding_task",
        task.id,
        "offboarding_auto_completed:#{task.id}"
      )

    notify_groups(responsible_groups(offboarding, task), attrs, nil)
  end

  # Akun/karyawan dinonaktifkan dari offboarding -> HR manage lain.
  defp notify_deactivated(offboarding, actor, history, kind) do
    {event_type, title, what} =
      case kind do
        :account ->
          {"offboarding_account_deactivated", "Akun karyawan dinonaktifkan",
           "Akun HRIS #{offboarding.snapshot_name} sudah dinonaktifkan"}

        :employee ->
          {"offboarding_employee_deactivated", "Data karyawan dinonaktifkan",
           "Data karyawan #{offboarding.snapshot_name} sudah dinonaktifkan"}
      end

    attrs =
      base_attrs(
        event_type,
        title,
        what <> " dalam proses keluarnya.",
        "Satu penonaktifan dalam proses keluar karyawan sudah dilakukan. " <>
          "Buka HRIS untuk rinciannya.",
        "employee_offboarding",
        offboarding.id,
        "#{event_type}:#{offboarding.id}:#{history.id}"
      )

    notify_groups([{hr_manage_ids(), hr_path(offboarding)}], attrs, actor && actor.id)
  end

  ## Worker harian: sinkron tugas otomatis + pengingat (§9)

  @doc """
  Catat `auto_completed_at` tugas otomatis yang baru terpenuhi
  (sekali, dedupe kabar), tandai offboarding selesai bila semua
  tuntas, dan buka kembali offboarding selesai (bukan selesai
  manual beralasan) yang tugas otomatisnya kembali belum selesai
  karena data pendukung hilang.
  """
  def sync_auto_tasks(today \\ Attendance.jakarta_today()) do
    offboardings =
      Repo.all(
        from o in EmployeeOffboarding,
          where:
            o.status == "berjalan" or
              (o.status == "selesai" and is_nil(o.completed_reason)),
          order_by: [asc: o.id]
      )

    Enum.reduce(
      offboardings,
      %{auto_completed: 0, offboardings_completed: 0, reopened: 0},
      fn offboarding, acc ->
        {:ok, counts} =
          Notifications.transact(fn ->
            {:ok, sync_one_offboarding(offboarding.id, today)}
          end)

        Map.merge(acc, counts, fn _key, a, b -> a + b end)
      end
    )
  end

  defp sync_one_offboarding(offboarding_id, today) do
    {:ok, offboarding} = lock_offboarding(offboarding_id)

    auto_completed =
      offboarding.tasks
      |> Enum.filter(
        &(Task.auto?(&1) and &1.status != "dilewati" and is_nil(&1.auto_completed_at))
      )
      |> Enum.count(fn task ->
        if task_state(task, offboarding, today).status == "selesai" do
          {:ok, task} =
            task
            |> Task.changeset(%{auto_completed_at: Attendance.utc_now()})
            |> Repo.update()

          insert_history!(
            offboarding,
            task,
            nil,
            "tugas_otomatis_terpenuhi",
            "belum",
            "selesai",
            detail: task.title
          )

          notify_auto_completed(offboarding, task)
          true
        else
          false
        end
      end)

    offboarding = preload_offboarding(offboarding)
    entry = decorate(offboarding, today, nil)

    cond do
      offboarding.status == "berjalan" and entry.total > 0 and entry.done == entry.total ->
        maybe_complete_offboarding(offboarding, nil)
        %{auto_completed: auto_completed, offboardings_completed: 1, reopened: 0}

      offboarding.status == "selesai" and entry.done < entry.total ->
        {:ok, offboarding} =
          offboarding
          |> EmployeeOffboarding.changeset(%{
            status: "berjalan",
            completed_at: nil,
            completed_by_id: nil
          })
          |> Repo.update()

        history =
          insert_history!(offboarding, nil, nil, "dibuka_kembali", "selesai", "berjalan",
            detail: "Tugas otomatis kembali belum selesai"
          )

        attrs =
          base_attrs(
            "offboarding_reopened",
            "Proses keluar karyawan dibuka kembali",
            "Proses keluar #{offboarding.snapshot_name} dibuka kembali karena ada tugas " <>
              "yang kembali belum selesai. Lihat checklist di HRIS.",
            "Proses keluar karyawan dibuka kembali karena ada tugas yang kembali " <>
              "belum selesai. Buka HRIS untuk rinciannya.",
            "employee_offboarding",
            offboarding.id,
            "offboarding_reopened:#{offboarding.id}:#{history.id}"
          )

        notify_groups(party_groups(offboarding), attrs, nil)
        %{auto_completed: auto_completed, offboardings_completed: 0, reopened: 1}

      true ->
        %{auto_completed: auto_completed, offboardings_completed: 0, reopened: 0}
    end
  end

  @doc """
  Pengingat tenggat tugas belum selesai offboarding berjalan ke
  penanggung jawabnya, pola bucket onboarding: H-1 (tenggat 1-2
  hari lagi), hari-H, lewat (sekali saat pertama lewat). Dedupe
  per tugas + bucket + tanggal tenggat. Karyawan yang tidak
  dikabari/meninggal tidak menerima apa pun.
  """
  def send_task_reminders(today \\ Attendance.jakarta_today()) do
    entries =
      EmployeeOffboarding
      |> where([o], o.status == "berjalan")
      |> Repo.all()
      |> Enum.map(&preload_offboarding/1)
      |> Enum.map(&decorate(&1, today, nil))

    results =
      Enum.flat_map(entries, fn entry ->
        offboarding = entry.offboarding

        Enum.flat_map(entry.tasks, fn task_entry ->
          task = task_entry.task
          days_left = Date.diff(task.due_on, today)

          bucket =
            cond do
              task_entry.status != "belum" -> nil
              days_left in 1..2 -> "h1"
              days_left == 0 -> "hari_h"
              days_left < 0 -> "lewat"
              true -> nil
            end

          if bucket do
            when_text =
              cond do
                days_left > 1 -> "tenggat #{days_left} hari lagi (#{format_date(task.due_on)})"
                days_left == 1 -> "tenggat besok (#{format_date(task.due_on)})"
                days_left == 0 -> "tenggat hari ini (#{format_date(task.due_on)})"
                true -> "sudah lewat tenggat sejak #{format_date(task.due_on)}"
              end

            attrs =
              base_attrs(
                "offboarding_task_reminder",
                "Pengingat tugas proses keluar karyawan",
                "Tugas \"#{task.title}\" proses keluar #{offboarding.snapshot_name} #{when_text}.",
                "Satu tugas proses keluar karyawan #{when_text}. Buka HRIS untuk rinciannya.",
                "offboarding_task",
                task.id,
                "offboarding_reminder:#{task.id}:#{bucket}:#{task.due_on}"
              )

            [notify_groups(responsible_groups(offboarding, task), attrs, nil)]
          else
            []
          end
        end)
      end)

    Notifications.merge_results(results)
  end

  @doc """
  Ringkasan mingguan ke pemegang `offboarding.manage` (dedupe
  per minggu ISO): jumlah berjalan + tugas lewat tenggat, tugas
  akun belum dinonaktifkan yang lewat ditandai menonjol (risiko
  keamanan). Tanpa nama/jenis di kabar/email. Hanya bila ada
  yang lewat tenggat.
  """
  def send_overdue_summary(today \\ Attendance.jakarta_today()) do
    entries =
      EmployeeOffboarding
      |> where([o], o.status == "berjalan")
      |> Repo.all()
      |> Enum.map(&preload_offboarding/1)
      |> Enum.map(&decorate(&1, today, nil))

    overdue = Enum.sum(Enum.map(entries, & &1.overdue_count))
    account_overdue = Enum.count(entries, & &1.account_overdue?)

    if overdue == 0 do
      %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
    else
      {iso_year, iso_week} = :calendar.iso_week_number(Date.to_erl(today))

      account_text =
        if account_overdue > 0,
          do: " #{account_overdue} di antaranya akun belum dinonaktifkan.",
          else: ""

      body =
        "#{length(entries)} proses keluar berjalan, #{overdue} tugas lewat tenggat." <>
          account_text <> " Lihat daftar offboarding untuk rinciannya."

      attrs =
        base_attrs(
          "offboarding_overdue_summary",
          "Ringkasan offboarding mingguan",
          body,
          body,
          "employee_offboarding",
          nil,
          "offboarding_overdue_summary:#{iso_year}-W#{iso_week}"
        )
        |> Map.put(:path, "/hr/offboarding")

      Events.notify_permission_holders("offboarding.manage", attrs)
    end
  end

  ## Panel dashboard & laporan (§10.3-§10.4)

  @doc """
  Panel Offboarding dashboard HR (gate `offboarding.view` di
  pemanggil): berjalan + progres, tugas lewat tenggat (akun
  belum dinonaktifkan ditandai), hari terakhir 7 hari ke depan,
  kontrak berakhir 30 hari ke depan yang offboardingnya belum
  dimulai. Jenis keluar tidak tampil di panel.
  """
  def dashboard_panel(today \\ Attendance.jakarta_today()) do
    running =
      EmployeeOffboarding
      |> where([o], o.status == "berjalan")
      |> order_by([o], asc: o.effective_on, asc: o.id)
      |> Repo.all()
      |> Enum.map(&preload_offboarding/1)
      |> Enum.map(&decorate(&1, today, nil))

    horizon7 = Date.add(today, 7)

    effective_soon =
      Enum.filter(running, fn entry ->
        effective = entry.offboarding.effective_on
        Date.compare(effective, today) != :lt and Date.compare(effective, horizon7) != :gt
      end)

    horizon30 = Date.add(today, 30)

    contract_ending =
      Repo.all(
        from e in Employee,
          left_join: o in EmployeeOffboarding,
          on: o.employee_id == e.id and o.status == "berjalan",
          where:
            e.active == true and e.status == "kontrak" and
              not is_nil(e.contract_until) and e.contract_until >= ^today and
              e.contract_until <= ^horizon30 and is_nil(o.id),
          order_by: [asc: e.contract_until, asc: e.name],
          preload: [:department, :position]
      )

    %{
      running: Enum.take(running, 5),
      running_count: length(running),
      overdue_count: Enum.sum(Enum.map(running, & &1.overdue_count)),
      account_overdue_count: Enum.count(running, & &1.account_overdue?),
      effective_soon: Enum.take(effective_soon, 5),
      effective_soon_count: length(effective_soon),
      contract_ending: Enum.take(contract_ending, 5),
      contract_ending_count: length(contract_ending)
    }
  end

  @doc """
  Baris laporan offboarding (dipakai Hris.Reports): entri
  terdekorasi sesuai filter status/jenis/departemen/rentang
  hari terakhir. Tanpa rincian alasan/catatan/snapshot cuti.
  """
  def report_entries(filters, today \\ Attendance.jakarta_today()) do
    EmployeeOffboarding
    |> filter_status(filters[:status])
    |> filter_exit_type(filters[:exit_type])
    |> filter_department(filters[:department_id])
    |> filter_effective_range(filters[:date_from], filters[:date_to])
    |> order_by([o], asc: o.effective_on, asc: o.id)
    |> Repo.all()
    |> Enum.map(&preload_offboarding/1)
    |> Enum.map(&decorate(&1, today, nil))
  end

  defp filter_effective_range(query, %Date{} = from, %Date{} = to),
    do: where(query, [o], o.effective_on >= ^from and o.effective_on <= ^to)

  defp filter_effective_range(query, _from, _to), do: query

  ## Pembantu

  defp get_employee(employee_id) do
    case parse_id(employee_id) do
      nil -> nil
      int -> Repo.get(Employee, int)
    end
  end

  defp parse_exit_type(exit_type)
       when exit_type in ~w(resign kontrak_selesai pensiun phk meninggal),
       do: {:ok, exit_type}

  defp parse_exit_type(_exit_type), do: {:error, :invalid_exit_type}

  defp parse_required_date(%Date{} = date), do: {:ok, date}

  defp parse_required_date(value) when is_binary(value) and value != "" do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      {:error, _} -> {:error, :effective_on_required}
    end
  end

  defp parse_required_date(_value), do: {:error, :effective_on_required}

  defp parse_optional_date(nil), do: {:ok, nil}
  defp parse_optional_date(""), do: {:ok, nil}
  defp parse_optional_date(%Date{} = date), do: {:ok, date}

  defp parse_optional_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      {:error, _} -> {:error, :invalid_date}
    end
  end

  defp parse_optional_date(_value), do: {:error, :invalid_date}

  defp parse_boolean(value, _default) when value in [true, "true", "1", "on"], do: true
  defp parse_boolean(value, _default) when value in [false, "false", "0", "off"], do: false
  defp parse_boolean(_value, default), do: default

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp parse_id(_id), do: nil

  defp stringify_keys(attrs) when is_map(attrs) do
    Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
  end

  defp trim_or_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_or_nil(_value), do: nil

  defp map_ok({:ok, value}, fun), do: {:ok, fun.(value)}
  defp map_ok({:error, _} = error, _fun), do: error

  def format_date(%Date{} = date), do: Calendar.strftime(date, "%d/%m/%Y")
  def format_date(_date), do: "-"
end
