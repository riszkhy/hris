defmodule Hris.Onboarding do
  @moduledoc """
  Onboarding karyawan (FR-15 Sprint 17, disetujui Riszkhy 23 Des
  2026 termasuk semua default usulan spesifikasi Sprint 17).

  Keputusan yang mengikat:

  - OI-36: offboarding terpisah, tidak dibangun di sini.
  - OI-37: template bawaan manufaktur 12 tugas ter-seed idempoten
    saat bootstrap; HR menyuntingnya, suntingan tidak mengubah
    onboarding berjalan karena tugas tersalin snapshot saat mulai.
  - OI-38: tidak ada role IT; tugas label bebas ("Gudang APD",
    "IT") dicentang HR di sistem.
  - OI-39: buddy cukup penunjuk akun opsional per tugas
    (`assignee_user_id`), tanpa permission khusus.
  - OI-40: konversi rekrutmen memulai onboarding otomatis dalam
    transaksi yang sama (checkbox bisa dimatikan; template
    kosong/gagal tidak menggagalkan konversi). Karyawan
    manual/impor tidak otomatis — HR memulai manual.
  - Tugas otomatis (dokumen wajib, akun, shift, pelatihan wajib)
    statusnya dihitung dari data nyata setiap dibaca, tidak bisa
    dicentang manual; data pendukung hilang -> kembali belum
    selesai berpenanda pernah terpenuhi. Jalan keluar selain
    memenuhi data hanya HR melewati beralasan.
  - Lewati hanya HR beralasan; buka kembali beralasan oleh HR atau
    penanggung jawab yang mencentang; semua masuk riwayat.
  - Permission `onboarding.view`/`onboarding.manage` (31 -> 33);
    atasan/karyawan/penunjuk akun mengakses lewat hubungan
    karyawan, satu fungsi otorisasi `can_view_onboarding?/2`.
  - Notifikasi kategori `onboarding`; email tanpa catatan/alasan.
  """

  import Ecto.Query, warn: false
  require Logger

  alias Hris.Accounts.User
  alias Hris.Attendance
  alias Hris.Authorization
  alias Hris.Documents
  alias Hris.Employees.Employee
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Repo
  alias Hris.Scheduling
  alias Hris.Scheduling.ShiftAssignment
  alias Hris.Training.{Catalog, Participant, Session}

  alias Hris.Onboarding.{
    EmployeeOnboarding,
    History,
    Task,
    Template,
    TemplateTask
  }

  @default_template_name "Onboarding Karyawan Baru (Manufaktur)"

  # {judul, penanggung jawab, label, offset hari, jenis, status berlaku}
  @default_tasks [
    {"Kontrak kerja / surat pengangkatan ditandatangani", "hr", nil, -3, "manual",
     ["tetap", "kontrak"]},
    {"Dokumen wajib lengkap (KTP, KK, ijazah, kontrak sesuai status)", "hr", nil, 0,
     "documents_complete", []},
    {"Akun HRIS aktif dan password sementara sudah diganti", "hr", nil, 0, "account_ready", []},
    {"Jadwal shift terassign", "hr", nil, 0, "shift_assigned", []},
    {"Serah terima APD dan seragam", "label", "Gudang APD", 0, "manual", []},
    {"Pengenalan K3 dan SOP area kerja", "atasan", nil, 3, "manual", []},
    {"Pengenalan departemen dan rekan satu tim", "atasan", nil, 3, "manual", []},
    {"Buddy/mentor ditunjuk dan dikenalkan", "atasan", nil, 1, "manual", []},
    {"Terdaftar pelatihan wajib sesuai jabatan/departemen", "hr", nil, 7,
     "mandatory_training_registered", []},
    {"Penjelasan aturan absensi, lembur, cuti, dan slip gaji", "hr", nil, 7, "manual", []},
    {"Evaluasi minggu pertama dengan atasan", "atasan", nil, 7, "manual", []},
    {"Konfirmasi kesiapan kerja penuh", "atasan", nil, 30, "manual", []}
  ]

  ## Permission & akses

  @doc "True bila actor boleh melihat modul onboarding HR (view atau manage)."
  def can_view?(actor),
    do:
      Authorization.can?(actor, "onboarding.view") or
        Authorization.can?(actor, "onboarding.manage")

  @doc "True bila actor boleh mengelola template & onboarding."
  def can_manage?(actor), do: Authorization.can?(actor, "onboarding.manage")

  defp ensure_manage(actor) do
    if can_manage?(actor), do: :ok, else: {:error, :unauthorized}
  end

  @doc "Data karyawan terhubung ke akun actor, atau nil."
  def employee_for_actor(%User{id: user_id}), do: Scheduling.employee_for_user(user_id)
  def employee_for_actor(_actor), do: nil

  @doc """
  Flag menu sidebar: Onboarding Saya hanya bila ada onboarding
  berjalan miliknya (atau tugas berjalan yang ditunjuk ke akunnya,
  mis. buddy); Onboarding Bawahan hanya bila ada bawahan snapshot
  yang onboardingnya berjalan. Navigasi bawah HP tetap 6.
  """
  def menu_flags(%User{status: "aktif"} = user) do
    employee = employee_for_actor(user)

    own =
      (employee &&
         Repo.exists?(
           from o in EmployeeOnboarding,
             where: o.employee_id == ^employee.id and o.status == "berjalan"
         )) ||
        Repo.exists?(
          from t in Task,
            join: o in EmployeeOnboarding,
            on: o.id == t.onboarding_id,
            where: t.assignee_user_id == ^user.id and o.status == "berjalan"
        )

    atasan =
      employee &&
        Repo.exists?(
          from o in EmployeeOnboarding,
            where: o.supervisor_id == ^employee.id and o.status == "berjalan"
        )

    %{employee: !!own, atasan: !!atasan}
  end

  def menu_flags(_user), do: %{employee: false, atasan: false}

  @doc """
  Satu fungsi otorisasi per onboarding (spesifikasi §7.3), dipakai
  UI dan konteks: pemegang view/manage semua; karyawan dirinya;
  atasan langsung snapshot bawahannya; penunjuk akun onboarding
  tugasnya. Selain itu tidak.
  """
  def access(actor, %EmployeeOnboarding{} = onboarding) do
    actor_employee = employee_for_actor(actor)

    %{
      hr_view: can_view?(actor),
      hr_manage: can_manage?(actor),
      own: not is_nil(actor_employee) and actor_employee.id == onboarding.employee_id,
      supervisor:
        not is_nil(actor_employee) and not is_nil(onboarding.supervisor_id) and
          actor_employee.id == onboarding.supervisor_id,
      assignee:
        not is_nil(actor) and
          Repo.exists?(
            from t in Task,
              where: t.onboarding_id == ^onboarding.id and t.assignee_user_id == ^actor.id
          )
    }
  end

  def can_view_onboarding?(actor, %EmployeeOnboarding{} = onboarding) do
    access = access(actor, onboarding)
    access.hr_view or access.own or access.supervisor or access.assignee
  end

  def can_view_onboarding?(_actor, _onboarding), do: false

  @doc """
  True bila actor penanggung jawab tugas manual ini (§4.2):
  penunjuk akun, atau menurut jenisnya — hr/label pemegang
  manage, atasan snapshot (tanpa atasan/akun atasan -> HR),
  karyawan dirinya sendiri.
  """
  def can_complete_task?(actor, %EmployeeOnboarding{} = onboarding, %Task{} = task) do
    cond do
      is_nil(actor) or actor.status != "aktif" ->
        false

      task.assignee_user_id == actor.id ->
        true

      task.assignee_kind in ["hr", "label"] ->
        can_manage?(actor)

      task.assignee_kind == "atasan" ->
        supervisor_user_id(onboarding) == actor.id or
          (is_nil(supervisor_user_id(onboarding)) and can_manage?(actor))

      task.assignee_kind == "karyawan" ->
        employee_user_id(onboarding) == actor.id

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
  deploy berikutnya (pola template appraisal Sprint 15).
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
                  "Checklist kesiapan karyawan baru manufaktur (OI-37): 12 tugas, " <>
                    "4 otomatis dari data nyata. Sunting sesuai kebutuhan perusahaan.",
                is_default: true,
                active: true
              })
              |> Repo.insert()

            @default_tasks
            |> Enum.with_index(1)
            |> Enum.each(fn {{title, kind, label, offset, task_kind, statuses}, index} ->
              {:ok, _task} =
                %TemplateTask{template_id: template.id}
                |> TemplateTask.changeset(%{
                  title: title,
                  assignee_kind: kind,
                  assignee_label: label,
                  due_offset_days: offset,
                  kind: task_kind,
                  applies_to_statuses: statuses,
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

  @doc "Template bawaan aktif (yang dipakai onboarding baru), atau nil."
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

  @doc "Hapus tugas template; onboarding berjalan tidak berubah (snapshot, FK nilify)."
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

  # Form UI mengirim applies_to_statuses sebagai daftar checkbox
  # (atau map indeks dari Phoenix); kosong = semua status.
  defp normalize_task_attrs(attrs) do
    attrs = stringify_keys(attrs)

    # Kunci absen = tidak diubah (update sebagian); form UI selalu
    # mengirim penanda kosong supaya "semua status" tetap bisa
    # dipilih dengan mengosongkan semua checkbox.
    if Map.has_key?(attrs, "applies_to_statuses") do
      statuses =
        case attrs["applies_to_statuses"] do
          list when is_list(list) -> list
          map when is_map(map) -> map |> Map.values() |> List.flatten()
          _ -> []
        end

      Map.put(attrs, "applies_to_statuses", statuses)
    else
      attrs
    end
  end

  ## Mulai onboarding

  @doc """
  Mulai onboarding manual oleh HR (§5.2): karyawan manual/impor/
  transfer/susulan. `attrs["start_on"]` default `hire_date`
  karyawan. Karyawan yang sudah punya onboarding berjalan ditolak
  `{:error, {:already_running, onboarding}}`.
  """
  def start_onboarding(actor, employee_id, attrs \\ %{}) do
    attrs = stringify_keys(attrs)

    with :ok <- ensure_manage(actor),
         %Employee{} = employee <- get_employee(employee_id) do
      start_on = parse_date_or(attrs["start_on"], employee.hire_date)

      Notifications.transact(fn ->
        do_start(actor, employee, start_on, "manual")
      end)
    else
      nil -> {:error, :employee_not_found}
      {:error, _} = error -> error
    end
  end

  @doc """
  Pemicu otomatis konversi rekrutmen (§5.1, OI-40), dipanggil di
  dalam transaksi konversi yang sama. Template kosong/tidak ada
  atau kegagalan membuat onboarding tidak menggagalkan konversi:
  dicatat log + kabar ke HR, mengembalikan `{:ok, nil}`. Savepoint
  supaya kegagalan insert tidak mengabort transaksi konversi.
  """
  def start_from_recruitment(actor, %Employee{} = employee) do
    # Error yang diketahui (template kosong/sudah berjalan)
    # dikembalikan sebagai nilai, bukan rollback: rollback
    # savepoint di dalam transaksi konversi menandai transaksi
    # luar ikut rollback di DBConnection. Savepoint hanya untuk
    # kegagalan insert tak terduga (exception di bawah).
    result =
      Repo.transaction(
        fn -> do_start(actor, employee, employee.hire_date, "rekrutmen") end,
        mode: :savepoint
      )

    case result do
      {:ok, {:ok, onboarding}} ->
        {:ok, onboarding}

      {:ok, {:error, reason}} ->
        Logger.warning(
          "onboarding otomatis konversi karyawan #{employee.employee_code} " <>
            "tidak dimulai: #{failure_label(reason)}"
        )

        notify_start_failed(employee, actor)
        {:ok, nil}

      {:error, reason} ->
        Logger.warning(
          "onboarding otomatis konversi karyawan #{employee.employee_code} " <>
            "tidak dimulai: #{failure_label(reason)}"
        )

        notify_start_failed(employee, actor)
        {:ok, nil}
    end
  rescue
    error ->
      Logger.warning(
        "onboarding otomatis konversi karyawan #{employee.employee_code} " <>
          "gagal: #{inspect(error.__struct__)}"
      )

      notify_start_failed(employee, actor)
      {:ok, nil}
  end

  # Inti mulai: snapshot tugas template aktif yang cocok status
  # karyawan, tenggat relatif start_on. Berjalan di dalam transaksi
  # pemanggil (manual: Notifications.transact; rekrutmen: savepoint
  # di dalam transaksi konversi).
  defp do_start(actor, %Employee{} = employee, start_on, source) do
    employee = Repo.preload(employee, [:department, :position, :supervisor])
    template = default_template()

    cond do
      is_nil(start_on) ->
        {:error, :start_on_required}

      is_nil(template) ->
        {:error, :template_missing}

      true ->
        template_tasks =
          Enum.filter(template.tasks, fn task ->
            task.active and TemplateTask.applies_to?(task, employee.status)
          end)

        cond do
          template_tasks == [] ->
            {:error, :template_empty}

          running = running_for_employee(employee.id) ->
            {:error, {:already_running, running}}

          true ->
            insert_onboarding(actor, employee, template, template_tasks, start_on, source)
        end
    end
  end

  defp insert_onboarding(actor, employee, template, template_tasks, start_on, source) do
    attrs = %{
      employee_id: employee.id,
      template_id: template.id,
      start_on: start_on,
      status: "berjalan",
      source: source,
      snapshot_name: employee.name,
      snapshot_department: employee.department && employee.department.name,
      snapshot_position: employee.position && employee.position.name,
      snapshot_supervisor_name: employee.supervisor && employee.supervisor.name,
      department_id: employee.department_id,
      position_id: employee.position_id,
      supervisor_id: employee.supervisor_id,
      started_by_id: actor && actor.id
    }

    case %EmployeeOnboarding{} |> EmployeeOnboarding.changeset(attrs) |> Repo.insert() do
      {:ok, onboarding} ->
        Enum.each(template_tasks, fn template_task ->
          {:ok, _task} =
            %Task{}
            |> Task.changeset(%{
              onboarding_id: onboarding.id,
              template_task_id: template_task.id,
              title: template_task.title,
              description: template_task.description,
              assignee_kind: template_task.assignee_kind,
              assignee_label: template_task.assignee_label,
              kind: template_task.kind,
              due_on: Date.add(start_on, template_task.due_offset_days),
              sort_order: template_task.sort_order,
              status: "belum"
            })
            |> Repo.insert()
        end)

        history =
          insert_history!(onboarding, nil, actor, "dimulai", nil, "berjalan",
            detail:
              if(source == "rekrutmen",
                do: "Dimulai otomatis dari konversi rekrutmen",
                else: "Dimulai manual oleh HR"
              )
          )

        onboarding = preload_onboarding(onboarding)
        notify_started(onboarding, actor, history)
        {:ok, onboarding}

      {:error, changeset} ->
        # Balapan dua request: partial unique index yang menolak;
        # kembalikan onboarding berjalan yang menang balapan.
        if running = running_for_employee(employee.id) do
          {:error, {:already_running, running}}
        else
          {:error, changeset}
        end
    end
  end

  defp notify_start_failed(employee, actor) do
    attrs = %{
      event_type: "onboarding_start_failed",
      category: "onboarding",
      title: "Onboarding belum dimulai",
      body:
        "Onboarding #{employee.name} (#{employee.employee_code}) belum dimulai otomatis " <>
          "karena template checklist kosong/tidak tersedia. Mulai manual dari menu Onboarding.",
      path: "/hr/onboarding",
      entity_type: "employee",
      entity_id: employee.id,
      dedupe_key: "onboarding_start_failed:#{employee.id}"
    }

    Events.notify_permission_holders("onboarding.manage", attrs,
      exclude_user_ids: [actor && actor.id]
    )
  end

  defp failure_label({:already_running, _onboarding}), do: "sudah ada onboarding berjalan"
  defp failure_label(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp failure_label(%Ecto.Changeset{}), do: "data onboarding tidak valid"
  defp failure_label(_reason), do: "kesalahan tidak terduga"

  ## Baca & progres

  def get_onboarding(id) do
    case parse_id(id) do
      nil -> nil
      int -> EmployeeOnboarding |> Repo.get(int) |> preload_onboarding()
    end
  end

  defp preload_onboarding(nil), do: nil

  defp preload_onboarding(%EmployeeOnboarding{} = onboarding) do
    Repo.preload(
      onboarding,
      [
        :employee,
        :department,
        :position,
        :supervisor,
        :started_by,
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
    EmployeeOnboarding
    |> where([o], o.employee_id == ^employee_id and o.status == "berjalan")
    |> Repo.one()
    |> preload_onboarding()
  end

  @doc "Onboarding terakhir karyawan (panel halaman karyawan), atau nil."
  def latest_for_employee(employee_id) do
    EmployeeOnboarding
    |> where([o], o.employee_id == ^employee_id)
    |> order_by([o], desc: o.inserted_at, desc: o.id)
    |> limit(1)
    |> Repo.one()
    |> preload_onboarding()
  end

  @doc """
  Daftar onboarding HR terfilter (§4.3): `:status`,
  `:department_id`, `:overdue` (ada tugas lewat tenggat),
  `:recent` (mulai 30 hari terakhir), `:search` (nama snapshot).
  Setiap entri terdekorasi progres + hitungan lewat tenggat.
  """
  def list_onboardings(opts \\ []) do
    today = Keyword.get(opts, :today, Attendance.jakarta_today())
    actor = Keyword.get(opts, :actor)

    EmployeeOnboarding
    |> filter_status(Keyword.get(opts, :status))
    |> filter_department(Keyword.get(opts, :department_id))
    |> filter_search(Keyword.get(opts, :search))
    |> order_by([o], desc: o.start_on, desc: o.id)
    |> limit(500)
    |> Repo.all()
    |> Enum.map(&preload_onboarding/1)
    |> Enum.map(&decorate(&1, today, actor))
    |> filter_overdue(Keyword.get(opts, :overdue, false))
    |> filter_recent(Keyword.get(opts, :recent, false), today)
  end

  defp filter_status(query, status) when status in ~w(berjalan selesai dibatalkan),
    do: where(query, [o], o.status == ^status)

  defp filter_status(query, _status), do: query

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

  defp filter_recent(entries, true, today) do
    since = Date.add(today, -30)
    Enum.filter(entries, &(Date.compare(&1.onboarding.start_on, since) != :lt))
  end

  defp filter_recent(entries, _false, _today), do: entries

  @doc """
  Dekorasi onboarding untuk layar/laporan: keadaan tiap tugas
  (tugas otomatis dihitung dari data nyata), progres persen bulat
  (selesai + dilewati / total), jumlah lewat tenggat terhadap
  `today` Jakarta. `actor` menentukan rincian dokumen yang boleh
  tampil (§11).
  """
  def decorate(
        %EmployeeOnboarding{} = onboarding,
        today \\ Attendance.jakarta_today(),
        actor \\ nil
      ) do
    onboarding = ensure_tasks(onboarding)

    task_entries =
      Enum.map(onboarding.tasks, fn task ->
        state = task_state(task, onboarding, today)

        %{
          task: task,
          status: state.status,
          auto: Task.auto?(task),
          marker: state.marker,
          detail: detail_text(state, actor, onboarding),
          overdue:
            onboarding.status == "berjalan" and state.status == "belum" and
              Date.compare(task.due_on, today) == :lt
        }
      end)

    total = length(task_entries)
    done = Enum.count(task_entries, &(&1.status in ["selesai", "dilewati"]))

    %{
      onboarding: onboarding,
      tasks: task_entries,
      total: total,
      done: done,
      progress_percent: if(total == 0, do: 0, else: round(done * 100 / total)),
      overdue_count: Enum.count(task_entries, & &1.overdue)
    }
  end

  defp ensure_tasks(%EmployeeOnboarding{tasks: tasks} = onboarding) when is_list(tasks),
    do: onboarding

  defp ensure_tasks(%EmployeeOnboarding{} = onboarding), do: preload_onboarding(onboarding)

  @doc "Onboarding berjalan milik karyawan (Onboarding Saya), terdekorasi, atau nil."
  def my_onboarding(employee_id, actor \\ nil, today \\ Attendance.jakarta_today()) do
    case running_for_employee(employee_id) do
      nil -> nil
      onboarding -> decorate(onboarding, today, actor)
    end
  end

  @doc "Onboarding berjalan bawahan snapshot atasan (Onboarding Bawahan), terdekorasi."
  def subordinate_onboardings(
        supervisor_employee_id,
        actor \\ nil,
        today \\ Attendance.jakarta_today()
      ) do
    EmployeeOnboarding
    |> where([o], o.supervisor_id == ^supervisor_employee_id and o.status == "berjalan")
    |> order_by([o], asc: o.start_on, asc: o.id)
    |> Repo.all()
    |> Enum.map(&preload_onboarding/1)
    |> Enum.map(&decorate(&1, today, actor))
  end

  @doc "Tugas berjalan yang ditunjuk ke akun ini (mis. buddy), beserta onboardingnya."
  def assigned_tasks(user_id, today \\ Attendance.jakarta_today()) do
    Repo.all(
      from t in Task,
        join: o in EmployeeOnboarding,
        on: o.id == t.onboarding_id,
        where: t.assignee_user_id == ^user_id and o.status == "berjalan",
        order_by: [asc: t.due_on, asc: t.id],
        preload: [:assignee_user]
    )
    |> Enum.map(fn task ->
      onboarding = get_onboarding(task.onboarding_id)
      entry = decorate(onboarding, today, nil)
      task_entry = Enum.find(entry.tasks, &(&1.task.id == task.id))
      %{onboarding: onboarding, task_entry: task_entry}
    end)
  end

  ## Tugas otomatis dari data nyata (§6)

  @doc """
  Keadaan satu tugas saat dibaca: `%{status, marker, detail}`.
  Manual dari kolom tersimpan; otomatis dihitung dari data nyata
  (dilewati beralasan tetap dilewati). Marker:
  `:no_mandatory_training` (terpenuhi karena tidak ada pelatihan
  wajib berlaku), `:previously_fulfilled` (pernah terpenuhi,
  data pendukung kini hilang).
  """
  def task_state(%Task{status: "dilewati"}, _onboarding, _today) do
    %{status: "dilewati", marker: nil, detail: %{}}
  end

  def task_state(%Task{kind: "manual"} = task, _onboarding, _today) do
    %{status: task.status, marker: nil, detail: %{}}
  end

  def task_state(%Task{} = task, %EmployeeOnboarding{} = onboarding, today) do
    auto = auto_state(task, onboarding, today)

    cond do
      auto.satisfied ->
        %{status: "selesai", marker: auto.marker, detail: auto.detail}

      not is_nil(task.auto_completed_at) ->
        %{status: "belum", marker: :previously_fulfilled, detail: auto.detail}

      true ->
        %{status: "belum", marker: nil, detail: auto.detail}
    end
  end

  defp auto_state(%Task{kind: "documents_complete"}, onboarding, _today) do
    employee = onboarding_employee(onboarding)
    completeness = Documents.completeness(employee)

    %{
      satisfied: completeness.missing == [],
      marker: nil,
      detail: %{missing_kinds: completeness.missing}
    }
  end

  defp auto_state(%Task{kind: "account_ready"}, onboarding, _today) do
    employee = onboarding_employee(onboarding)

    user =
      employee.user_id &&
        Repo.one(
          from u in User,
            where: u.id == ^employee.user_id,
            select: %{status: u.status, must_change_password: u.must_change_password}
        )

    satisfied =
      match?(%{status: "aktif", must_change_password: false}, user)

    %{satisfied: satisfied, marker: nil, detail: %{account: user}}
  end

  defp auto_state(%Task{kind: "shift_assigned"}, onboarding, today) do
    start_on = onboarding.start_on

    satisfied =
      Repo.exists?(
        from a in ShiftAssignment,
          where:
            a.employee_id == ^onboarding.employee_id and
              ((a.effective_from <= ^today and
                  (is_nil(a.effective_until) or a.effective_until >= ^today)) or
                 (a.effective_from <= ^start_on and
                    (is_nil(a.effective_until) or a.effective_until >= ^start_on)))
      )

    %{satisfied: satisfied, marker: nil, detail: %{}}
  end

  defp auto_state(%Task{kind: "mandatory_training_registered"}, onboarding, _today) do
    employee = onboarding_employee(onboarding)
    catalogs = applicable_mandatory_catalogs(employee)

    if catalogs == [] do
      %{satisfied: true, marker: :no_mandatory_training, detail: %{missing_catalogs: []}}
    else
      missing =
        Enum.reject(catalogs, fn catalog ->
          Repo.exists?(
            from p in Participant,
              join: s in Session,
              on: s.id == p.session_id,
              where:
                p.employee_id == ^employee.id and s.catalog_id == ^catalog.id and
                  (p.status in ["terdaftar", "daftar_tunggu", "hadir", "selesai"] or
                     p.completion == "selesai")
          )
        end)

      %{
        satisfied: missing == [],
        marker: nil,
        detail: %{missing_catalogs: Enum.map(missing, & &1.title)}
      }
    end
  end

  # Katalog wajib aktif yang berlaku untuk karyawan: cakupan
  # departemen/jabatan kosong = semua; terisi = cocok salah satu
  # (pola kepatuhan FR-14).
  defp applicable_mandatory_catalogs(%Employee{} = employee) do
    Catalog
    |> where([c], c.is_mandatory == true and c.active == true)
    |> preload([:mandatory_departments, :mandatory_positions])
    |> Repo.all()
    |> Enum.filter(fn catalog ->
      department_ids = Enum.map(catalog.mandatory_departments, & &1.department_id)
      position_ids = Enum.map(catalog.mandatory_positions, & &1.position_id)

      (department_ids == [] and position_ids == []) or
        employee.department_id in department_ids or
        employee.position_id in position_ids
    end)
  end

  defp onboarding_employee(%EmployeeOnboarding{employee: %Employee{} = employee}),
    do: employee

  defp onboarding_employee(%EmployeeOnboarding{employee_id: employee_id}),
    do: Repo.get!(Employee, employee_id)

  # Rincian tampil per tugas otomatis. Jenis dokumen yang kurang
  # hanya ke pihak berhak dokumen (documents.view/manage atau
  # pemiliknya); atasan/penunjuk cukup "belum lengkap" (§11).
  defp detail_text(%{detail: %{missing_kinds: []}}, _actor, _onboarding),
    do: "Dokumen wajib lengkap."

  defp detail_text(%{detail: %{missing_kinds: missing}}, actor, onboarding) do
    if documents_detail_allowed?(actor, onboarding) do
      "Dokumen wajib belum lengkap: kurang " <>
        Enum.map_join(missing, ", ", &Documents.kind_label/1) <> "."
    else
      "Dokumen wajib belum lengkap."
    end
  end

  defp detail_text(%{detail: %{account: nil}}, _actor, _onboarding),
    do: "Karyawan belum terhubung akun HRIS."

  defp detail_text(
         %{detail: %{account: %{status: "menunggu_persetujuan"}}},
         _actor,
         _onboarding
       ),
       do: "Akun masih menunggu persetujuan System Admin."

  defp detail_text(%{detail: %{account: %{must_change_password: true}}}, _actor, _onboarding),
    do: "Password sementara belum diganti."

  defp detail_text(%{detail: %{account: %{status: "aktif"}}}, _actor, _onboarding),
    do: "Akun aktif dan password sudah diganti."

  defp detail_text(%{detail: %{account: _account}}, _actor, _onboarding),
    do: "Akun belum aktif."

  defp detail_text(%{marker: :no_mandatory_training}, _actor, _onboarding),
    do: "Tidak ada pelatihan wajib yang berlaku untuk karyawan ini."

  defp detail_text(%{detail: %{missing_catalogs: []}}, _actor, _onboarding),
    do: "Sudah terdaftar pelatihan wajib yang berlaku."

  defp detail_text(%{detail: %{missing_catalogs: titles}}, _actor, _onboarding),
    do: "Belum terdaftar: " <> Enum.join(titles, ", ") <> "."

  defp detail_text(_state, _actor, _onboarding), do: nil

  defp documents_detail_allowed?(actor, onboarding) do
    Authorization.can?(actor, "documents.view") or
      Authorization.can?(actor, "documents.manage") or
      (not is_nil(actor) and employee_user_id(onboarding) == actor.id)
  end

  @doc "Penanda tampil tugas otomatis (atau nil)."
  def marker_label(:no_mandatory_training), do: "Tidak ada pelatihan wajib berlaku"
  def marker_label(:previously_fulfilled), do: "Pernah terpenuhi, data pendukung hilang"
  def marker_label(_marker), do: nil

  ## Aksi tugas & onboarding (§4.4)

  @doc """
  Centang selesai tugas manual oleh penanggung jawabnya, catatan
  opsional. Tugas otomatis ditolak `{:error, :auto_task}` —
  statusnya dihitung, bukan diklaim.
  """
  def complete_task(actor, task_id, note \\ nil) do
    Notifications.transact(fn ->
      with {:ok, onboarding, task} <- lock_task(task_id),
           :ok <- ensure_running(onboarding),
           :ok <- ensure_manual(task),
           :ok <- ensure_can_complete(actor, onboarding, task),
           :ok <- ensure_task_open(task, onboarding) do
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
          insert_history!(onboarding, task, actor, "tugas_selesai", "belum", "selesai",
            detail: task.title
          )

        notify_task_completed(onboarding, task, actor, history)
        maybe_complete_onboarding(onboarding, actor)
        {:ok, Repo.preload(task, [:assignee_user, :completed_by])}
      end
    end)
  end

  @doc "Lewati tugas (manual/otomatis) hanya HR, wajib alasan."
  def skip_task(actor, task_id, reason) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, onboarding, task} <- lock_task(task_id),
           :ok <- ensure_running(onboarding),
           :ok <- ensure_reason(reason),
           :ok <- ensure_task_open(task, onboarding) do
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
          insert_history!(onboarding, task, actor, "tugas_dilewati", "belum", "dilewati",
            detail: task.title,
            reason: String.trim(reason)
          )

        notify_task_skipped_or_reopened(onboarding, task, actor, history, :skipped)
        maybe_complete_onboarding(onboarding, actor)
        {:ok, Repo.preload(task, [:assignee_user, :skipped_by])}
      end
    end)
  end

  @doc """
  Buka kembali tugas selesai/dilewati beralasan: HR atau
  penanggung jawab yang mencentang (dilewati hanya HR).
  Onboarding yang sudah selesai ikut kembali berjalan.
  """
  def reopen_task(actor, task_id, reason) do
    Notifications.transact(fn ->
      with {:ok, onboarding, task} <- lock_task(task_id),
           :ok <- ensure_not_cancelled(onboarding),
           :ok <- ensure_reason(reason),
           :ok <- ensure_can_reopen(actor, onboarding, task) do
        from_status = task_state(task, onboarding, Attendance.jakarta_today()).status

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
          insert_history!(onboarding, task, actor, "tugas_dibuka_kembali", from_status, "belum",
            detail: task.title,
            reason: String.trim(reason)
          )

        onboarding = reopen_onboarding_if_completed(onboarding, actor, reason)
        notify_task_skipped_or_reopened(onboarding, task, actor, history, :reopened)
        {:ok, Repo.preload(task, [:assignee_user])}
      end
    end)
  end

  @doc """
  Tunjuk akun spesifik ke tugas (mis. buddy/mentor, OI-39) oleh
  HR; `user_id` nil melepas penunjuk. Akun tertunjuk menerima
  kabar dan boleh mencentang tugas manualnya.
  """
  def assign_task_user(actor, task_id, user_id) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, onboarding, task} <- lock_task(task_id),
           :ok <- ensure_running(onboarding),
           {:ok, assignee} <- fetch_assignable_user(user_id) do
        {:ok, task} =
          task
          |> Task.changeset(%{assignee_user_id: assignee && assignee.id})
          |> Repo.update()

        insert_history!(onboarding, task, actor, "penunjuk_diubah", nil, nil,
          detail:
            if(assignee,
              do: "#{task.title} ditunjuk ke #{assignee.email}",
              else: "Penunjuk #{task.title} dilepas"
            )
        )

        if assignee && assignee.id != actor.id do
          Notifications.notify([assignee.id], %{
            event_type: "onboarding_task_reminder",
            category: "onboarding",
            title: "Anda ditunjuk tugas onboarding",
            body:
              "Anda ditunjuk untuk tugas \"#{task.title}\" onboarding " <>
                "#{onboarding.snapshot_name}, tenggat #{format_date(task.due_on)}.",
            path: "/hr/onboarding/#{onboarding.id}",
            entity_type: "onboarding_task",
            entity_id: task.id,
            dedupe_key: "onboarding_assigned:#{task.id}:#{assignee.id}:#{task.updated_at}"
          })
        end

        {:ok, Repo.preload(task, [:assignee_user])}
      end
    end)
  end

  @doc "Batalkan onboarding manual HR beralasan; riwayat tetap ada."
  def cancel_onboarding(actor, onboarding_id, reason) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, onboarding} <- lock_onboarding(onboarding_id),
           :ok <- ensure_running(onboarding),
           :ok <- ensure_reason(reason) do
        {:ok, onboarding} =
          onboarding
          |> EmployeeOnboarding.changeset(%{
            status: "dibatalkan",
            cancelled_at: Attendance.utc_now(),
            cancelled_by_id: actor.id,
            cancelled_reason: String.trim(reason)
          })
          |> Repo.update()

        history =
          insert_history!(onboarding, nil, actor, "dibatalkan", "berjalan", "dibatalkan",
            reason: String.trim(reason)
          )

        notify_cancelled(onboarding, actor, history)
        {:ok, preload_onboarding(onboarding)}
      end
    end)
  end

  @doc "Tandai selesai manual HR beralasan bila sisa tugas tidak relevan."
  def complete_onboarding_manual(actor, onboarding_id, reason) do
    Notifications.transact(fn ->
      with :ok <- ensure_manage(actor),
           {:ok, onboarding} <- lock_onboarding(onboarding_id),
           :ok <- ensure_running(onboarding),
           :ok <- ensure_reason(reason) do
        {:ok, onboarding} =
          onboarding
          |> EmployeeOnboarding.changeset(%{
            status: "selesai",
            completed_at: Attendance.utc_now(),
            completed_by_id: actor.id,
            completed_reason: String.trim(reason)
          })
          |> Repo.update()

        history =
          insert_history!(onboarding, nil, actor, "selesai_manual", "berjalan", "selesai",
            reason: String.trim(reason)
          )

        notify_completed(onboarding, actor, history)
        {:ok, preload_onboarding(onboarding)}
      end
    end)
  end

  # Selesai otomatis saat semua tugas tuntas (dihitung termasuk
  # tugas otomatis dari data nyata saat ini).
  defp maybe_complete_onboarding(%EmployeeOnboarding{status: "berjalan"} = onboarding, actor) do
    onboarding = preload_onboarding(onboarding)
    entry = decorate(onboarding, Attendance.jakarta_today(), actor)

    if entry.total > 0 and entry.done == entry.total do
      {:ok, onboarding} =
        onboarding
        |> EmployeeOnboarding.changeset(%{
          status: "selesai",
          completed_at: Attendance.utc_now(),
          completed_by_id: actor && actor.id,
          completed_reason: nil
        })
        |> Repo.update()

      history =
        insert_history!(onboarding, nil, actor, "selesai", "berjalan", "selesai")

      notify_completed(onboarding, actor, history)
      onboarding
    else
      onboarding
    end
  end

  defp maybe_complete_onboarding(onboarding, _actor), do: onboarding

  defp reopen_onboarding_if_completed(
         %EmployeeOnboarding{status: "selesai"} = onboarding,
         actor,
         reason
       ) do
    {:ok, onboarding} =
      onboarding
      |> EmployeeOnboarding.changeset(%{
        status: "berjalan",
        completed_at: nil,
        completed_by_id: nil,
        completed_reason: nil
      })
      |> Repo.update()

    insert_history!(onboarding, nil, actor, "dibuka_kembali", "selesai", "berjalan",
      reason: String.trim(reason)
    )

    onboarding
  end

  defp reopen_onboarding_if_completed(onboarding, _actor, _reason), do: onboarding

  defp lock_onboarding(onboarding_id) do
    case parse_id(onboarding_id) do
      nil ->
        {:error, :not_found}

      int ->
        case Repo.one(from o in EmployeeOnboarding, where: o.id == ^int, lock: "FOR UPDATE") do
          nil -> {:error, :not_found}
          onboarding -> {:ok, preload_onboarding(onboarding)}
        end
    end
  end

  defp lock_task(task_id) do
    case parse_id(task_id) do
      nil ->
        {:error, :not_found}

      int ->
        task =
          Repo.one(from t in Task, where: t.id == ^int, lock: "FOR UPDATE")

        if task do
          {:ok, onboarding} = lock_onboarding(task.onboarding_id)
          {:ok, onboarding, task}
        else
          {:error, :not_found}
        end
    end
  end

  defp ensure_running(%EmployeeOnboarding{status: "berjalan"}), do: :ok
  defp ensure_running(_onboarding), do: {:error, :not_running}

  defp ensure_not_cancelled(%EmployeeOnboarding{status: "dibatalkan"}),
    do: {:error, :not_running}

  defp ensure_not_cancelled(_onboarding), do: :ok

  defp ensure_manual(%Task{kind: "manual"}), do: :ok
  defp ensure_manual(_task), do: {:error, :auto_task}

  defp ensure_can_complete(actor, onboarding, task) do
    if can_complete_task?(actor, onboarding, task),
      do: :ok,
      else: {:error, :unauthorized}
  end

  defp ensure_task_open(task, onboarding) do
    if task_state(task, onboarding, Attendance.jakarta_today()).status == "belum",
      do: :ok,
      else: {:error, :task_not_open}
  end

  defp ensure_can_reopen(actor, onboarding, task) do
    state = task_state(task, onboarding, Attendance.jakarta_today())

    cond do
      state.status == "belum" ->
        {:error, :task_not_open}

      Task.auto?(task) and task.status != "dilewati" ->
        # Tugas otomatis terpenuhi tidak bisa dibuka manual; hanya
        # data pendukungnya yang berubah atau HR melewatinya.
        {:error, :auto_task}

      task.status == "dilewati" ->
        if can_manage?(actor), do: :ok, else: {:error, :unauthorized}

      can_manage?(actor) or task.completed_by_id == (actor && actor.id) or
          can_complete_task?(actor, onboarding, task) ->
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

  defp insert_history!(onboarding, task, actor, action, from_status, to_status, opts \\ []) do
    {:ok, history} =
      %History{}
      |> History.changeset(%{
        onboarding_id: onboarding.id,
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

  ## Notifikasi kategori onboarding (§8)

  defp hr_path(onboarding), do: "/hr/onboarding/#{onboarding.id}"

  defp supervisor_user_id(%EmployeeOnboarding{supervisor_id: nil}), do: nil

  defp supervisor_user_id(%EmployeeOnboarding{supervisor_id: supervisor_id}),
    do: Notifications.active_user_id_for_employee(supervisor_id)

  defp employee_user_id(%EmployeeOnboarding{employee_id: employee_id}),
    do: Notifications.active_user_id_for_employee(employee_id)

  defp hr_manage_ids do
    "onboarding.manage"
    |> Authorization.users_with_permission()
    |> Enum.map(& &1.id)
  end

  # Kelompok penerima {user_ids, path}: path beda per peran supaya
  # tautan email/in-app mendarat di layar yang boleh dibuka.
  defp party_groups(onboarding) do
    [
      {hr_manage_ids(), hr_path(onboarding)},
      {List.wrap(supervisor_user_id(onboarding)), "/atasan/onboarding"},
      {List.wrap(employee_user_id(onboarding)), "/onboarding-saya"}
    ]
  end

  defp responsible_groups(onboarding, task) do
    base =
      case task.assignee_kind do
        kind when kind in ["hr", "label"] ->
          [{hr_manage_ids(), hr_path(onboarding)}]

        "atasan" ->
          case supervisor_user_id(onboarding) do
            nil -> [{hr_manage_ids(), hr_path(onboarding)}]
            user_id -> [{[user_id], "/atasan/onboarding"}]
          end

        "karyawan" ->
          [{List.wrap(employee_user_id(onboarding)), "/onboarding-saya"}]
      end

    if task.assignee_user_id do
      base ++ [{[task.assignee_user_id], hr_path(onboarding)}]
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

  defp base_attrs(event_type, title, body, entity_type, entity_id, dedupe_key) do
    %{
      event_type: event_type,
      category: "onboarding",
      title: title,
      body: body,
      entity_type: entity_type,
      entity_id: entity_id,
      dedupe_key: dedupe_key
    }
  end

  defp notify_started(onboarding, actor, _history) do
    attrs =
      base_attrs(
        "onboarding_started",
        "Onboarding karyawan baru dimulai",
        "Onboarding #{onboarding.snapshot_name} dimulai, tanggal mulai kerja " <>
          "#{format_date(onboarding.start_on)}. Lihat checklist kesiapannya di HRIS.",
        "employee_onboarding",
        onboarding.id,
        "onboarding_started:#{onboarding.id}"
      )

    notify_groups(party_groups(onboarding), attrs, actor && actor.id)
  end

  defp notify_completed(onboarding, actor, history) do
    attrs =
      base_attrs(
        "onboarding_completed",
        "Onboarding selesai",
        "Onboarding #{onboarding.snapshot_name} sudah selesai. " <>
          "Selamat bergabung dan siap kerja penuh.",
        "employee_onboarding",
        onboarding.id,
        "onboarding_completed:#{onboarding.id}:#{history.id}"
      )

    notify_groups(party_groups(onboarding), attrs, actor && actor.id)
  end

  defp notify_cancelled(onboarding, actor, history) do
    attrs =
      base_attrs(
        "onboarding_cancelled",
        "Onboarding dibatalkan",
        "Onboarding #{onboarding.snapshot_name} dibatalkan oleh HR. " <>
          "Hubungi HR untuk keterangan lebih lanjut.",
        "employee_onboarding",
        onboarding.id,
        "onboarding_cancelled:#{onboarding.id}:#{history.id}"
      )

    groups = [
      {List.wrap(supervisor_user_id(onboarding)), "/atasan/onboarding"},
      {List.wrap(employee_user_id(onboarding)), "/onboarding-saya"}
    ]

    notify_groups(groups, attrs, actor && actor.id)
  end

  # Tugas manual selesai -> HR bila bukan HR yang mencentang (§8).
  defp notify_task_completed(onboarding, task, actor, history) do
    if can_manage?(actor) do
      %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
    else
      attrs =
        base_attrs(
          "onboarding_task_completed",
          "Tugas onboarding selesai",
          "Tugas \"#{task.title}\" onboarding #{onboarding.snapshot_name} sudah selesai.",
          "onboarding_task",
          task.id,
          "onboarding_task_completed:#{task.id}:#{history.id}"
        )

      notify_groups([{hr_manage_ids(), hr_path(onboarding)}], attrs, actor.id)
    end
  end

  # Dilewati/dibuka kembali -> penanggung jawab tugas + atasan,
  # tanpa alasan di kabar/email.
  defp notify_task_skipped_or_reopened(onboarding, task, actor, history, kind) do
    {event_type, title, verb} =
      case kind do
        :skipped ->
          {"onboarding_task_skipped", "Tugas onboarding dilewati", "dilewati"}

        :reopened ->
          {"onboarding_task_reopened", "Tugas onboarding dibuka kembali", "dibuka kembali"}
      end

    attrs =
      base_attrs(
        event_type,
        title,
        "Tugas \"#{task.title}\" onboarding #{onboarding.snapshot_name} #{verb} oleh HR. " <>
          "Lihat checklist di HRIS untuk rinciannya.",
        "onboarding_task",
        task.id,
        "#{event_type}:#{task.id}:#{history.id}"
      )

    groups =
      responsible_groups(onboarding, task) ++
        [{List.wrap(supervisor_user_id(onboarding)), "/atasan/onboarding"}]

    notify_groups(groups, attrs, actor && actor.id)
  end

  defp notify_auto_completed(onboarding, task) do
    attrs =
      base_attrs(
        "onboarding_auto_task_completed",
        "Tugas onboarding terpenuhi",
        "Tugas \"#{task.title}\" onboarding #{onboarding.snapshot_name} " <>
          "sudah terpenuhi berdasarkan data HRIS.",
        "onboarding_task",
        task.id,
        "onboarding_auto_completed:#{task.id}"
      )

    notify_groups(responsible_groups(onboarding, task), attrs, nil)
  end

  ## Worker harian: sinkron tugas otomatis + pengingat (§8)

  @doc """
  Catat `auto_completed_at` tugas otomatis yang baru terpenuhi
  (sekali, dedupe kabar), tandai onboarding selesai bila semua
  tuntas, dan buka kembali onboarding selesai (bukan selesai
  manual beralasan) yang tugas otomatisnya kembali belum selesai
  karena data pendukung hilang.
  """
  def sync_auto_tasks(today \\ Attendance.jakarta_today()) do
    onboardings =
      Repo.all(
        from o in EmployeeOnboarding,
          where:
            o.status == "berjalan" or
              (o.status == "selesai" and is_nil(o.completed_reason)),
          order_by: [asc: o.id]
      )

    Enum.reduce(
      onboardings,
      %{auto_completed: 0, onboardings_completed: 0, reopened: 0},
      fn onboarding, acc ->
        {:ok, counts} =
          Notifications.transact(fn ->
            {:ok, sync_one_onboarding(onboarding.id, today)}
          end)

        Map.merge(acc, counts, fn _key, a, b -> a + b end)
      end
    )
  end

  defp sync_one_onboarding(onboarding_id, today) do
    {:ok, onboarding} = lock_onboarding(onboarding_id)

    auto_completed =
      onboarding.tasks
      |> Enum.filter(
        &(Task.auto?(&1) and &1.status != "dilewati" and is_nil(&1.auto_completed_at))
      )
      |> Enum.count(fn task ->
        if task_state(task, onboarding, today).status == "selesai" do
          {:ok, task} =
            task
            |> Task.changeset(%{auto_completed_at: Attendance.utc_now()})
            |> Repo.update()

          insert_history!(onboarding, task, nil, "tugas_otomatis_terpenuhi", "belum", "selesai",
            detail: task.title
          )

          notify_auto_completed(onboarding, task)
          true
        else
          false
        end
      end)

    onboarding = preload_onboarding(onboarding)
    entry = decorate(onboarding, today, nil)

    cond do
      onboarding.status == "berjalan" and entry.total > 0 and entry.done == entry.total ->
        maybe_complete_onboarding(onboarding, nil)
        %{auto_completed: auto_completed, onboardings_completed: 1, reopened: 0}

      onboarding.status == "selesai" and entry.done < entry.total ->
        {:ok, onboarding} =
          onboarding
          |> EmployeeOnboarding.changeset(%{
            status: "berjalan",
            completed_at: nil,
            completed_by_id: nil
          })
          |> Repo.update()

        history =
          insert_history!(onboarding, nil, nil, "dibuka_kembali", "selesai", "berjalan",
            detail: "Tugas otomatis kembali belum selesai"
          )

        attrs =
          base_attrs(
            "onboarding_reopened",
            "Onboarding dibuka kembali",
            "Onboarding #{onboarding.snapshot_name} dibuka kembali karena ada tugas " <>
              "yang kembali belum selesai. Lihat checklist di HRIS.",
            "employee_onboarding",
            onboarding.id,
            "onboarding_reopened:#{onboarding.id}:#{history.id}"
          )

        notify_groups(party_groups(onboarding), attrs, nil)
        %{auto_completed: auto_completed, onboardings_completed: 0, reopened: 1}

      true ->
        %{auto_completed: auto_completed, onboardings_completed: 0, reopened: 0}
    end
  end

  @doc """
  Pengingat tenggat tugas belum selesai onboarding berjalan ke
  penanggung jawabnya, pola bucket supaya worker mati sehari
  tidak menghilangkan kabar: H-1 (tenggat 1-2 hari lagi),
  hari-H (tenggat hari ini), lewat (sekali saat pertama lewat).
  Dedupe per tugas + bucket + tanggal tenggat.
  """
  def send_task_reminders(today \\ Attendance.jakarta_today()) do
    entries =
      EmployeeOnboarding
      |> where([o], o.status == "berjalan")
      |> Repo.all()
      |> Enum.map(&preload_onboarding/1)
      |> Enum.map(&decorate(&1, today, nil))

    results =
      Enum.flat_map(entries, fn entry ->
        onboarding = entry.onboarding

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
                "onboarding_task_reminder",
                "Pengingat tugas onboarding",
                "Tugas \"#{task.title}\" onboarding #{onboarding.snapshot_name} #{when_text}.",
                "onboarding_task",
                task.id,
                "onboarding_reminder:#{task.id}:#{bucket}:#{task.due_on}"
              )

            [notify_groups(responsible_groups(onboarding, task), attrs, nil)]
          else
            []
          end
        end)
      end)

    Notifications.merge_results(results)
  end

  @doc """
  Ringkasan mingguan ke pemegang `onboarding.manage` (dedupe per
  minggu ISO): jumlah onboarding berjalan + tugas lewat tenggat,
  tanpa nama karyawan di kabar/email. Hanya bila ada yang lewat.
  """
  def send_overdue_summary(today \\ Attendance.jakarta_today()) do
    entries =
      EmployeeOnboarding
      |> where([o], o.status == "berjalan")
      |> Repo.all()
      |> Enum.map(&preload_onboarding/1)
      |> Enum.map(&decorate(&1, today, nil))

    overdue = Enum.sum(Enum.map(entries, & &1.overdue_count))

    if overdue == 0 do
      %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
    else
      {iso_year, iso_week} = :calendar.iso_week_number(Date.to_erl(today))

      attrs =
        base_attrs(
          "onboarding_overdue_summary",
          "Ringkasan onboarding mingguan",
          "#{length(entries)} onboarding berjalan, #{overdue} tugas lewat tenggat. " <>
            "Lihat daftar onboarding untuk rinciannya.",
          "employee_onboarding",
          nil,
          "onboarding_overdue_summary:#{iso_year}-W#{iso_week}"
        )
        |> Map.put(:path, "/hr/onboarding")

      Events.notify_permission_holders("onboarding.manage", attrs)
    end
  end

  ## Panel dashboard & laporan (§9)

  @doc """
  Panel Onboarding dashboard HR (gate `onboarding.view` di
  pemanggil): onboarding berjalan + progres, jumlah tugas lewat
  tenggat, karyawan aktif mulai 7 hari ke depan yang onboardingnya
  belum pernah dimulai (menangkap manual/impor yang lupa dimulai).
  """
  def dashboard_panel(today \\ Attendance.jakarta_today()) do
    running =
      EmployeeOnboarding
      |> where([o], o.status == "berjalan")
      |> order_by([o], asc: o.start_on, asc: o.id)
      |> Repo.all()
      |> Enum.map(&preload_onboarding/1)
      |> Enum.map(&decorate(&1, today, nil))

    horizon = Date.add(today, 7)

    starting_soon =
      Repo.all(
        from e in Employee,
          left_join: o in EmployeeOnboarding,
          on: o.employee_id == e.id,
          where:
            e.active == true and e.hire_date >= ^today and e.hire_date <= ^horizon and
              is_nil(o.id),
          order_by: [asc: e.hire_date, asc: e.name],
          preload: [:department, :position]
      )

    %{
      running: Enum.take(running, 5),
      running_count: length(running),
      overdue_count: Enum.sum(Enum.map(running, & &1.overdue_count)),
      starting_soon: Enum.take(starting_soon, 5),
      starting_soon_count: length(starting_soon)
    }
  end

  @doc """
  Baris laporan onboarding (dipakai Hris.Reports): entri
  terdekorasi sesuai filter status/departemen/rentang mulai.
  Tanpa catatan tugas/alasan di laporan.
  """
  def report_entries(filters, today \\ Attendance.jakarta_today()) do
    EmployeeOnboarding
    |> filter_status(filters[:status])
    |> filter_department(filters[:department_id])
    |> filter_start_range(filters[:date_from], filters[:date_to])
    |> order_by([o], asc: o.start_on, asc: o.id)
    |> Repo.all()
    |> Enum.map(&preload_onboarding/1)
    |> Enum.map(&decorate(&1, today, nil))
  end

  defp filter_start_range(query, %Date{} = from, %Date{} = to),
    do: where(query, [o], o.start_on >= ^from and o.start_on <= ^to)

  defp filter_start_range(query, _from, _to), do: query

  ## Pembantu

  defp get_employee(employee_id) do
    case parse_id(employee_id) do
      nil -> nil
      int -> Repo.get(Employee, int)
    end
  end

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp parse_id(_id), do: nil

  defp parse_date_or(%Date{} = date, _default), do: date

  defp parse_date_or(value, default) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      {:error, _reason} -> default
    end
  end

  defp parse_date_or(_value, default), do: default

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
