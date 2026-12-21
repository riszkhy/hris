defmodule Hris.Training do
  @moduledoc """
  Pelatihan (FR-14 Sprint 16, disetujui Riszkhy 21 Des 2026
  termasuk semua default usulan spesifikasi Sprint 16).

  Keputusan yang mengikat:

  - OI-32: peserta didaftarkan HR (`training.manage`), tunggal
    maupun massal per departemen; karyawan melihat jadwal +
    riwayat + sertifikatnya sendiri, atasan melihat bawahan
    langsung. Tidak ada daftar mandiri/approval atasan.
  - OI-31: katalog bisa wajib untuk departemen dan/atau jabatan
    (kosong = semua karyawan aktif); patuh = peserta selesai yang
    sertifikatnya terarsip belum kedaluwarsa (katalog bersertifikat)
    atau penyelesaian dalam masa berlaku kepatuhan (tanpa
    sertifikat). Panel kepatuhan + ringkasan mingguan ke
    `training.view` dan atasan, tanpa nama di email, tidak
    memblokir proses lain.
  - OI-33: LMS e-learning di luar scope; tautan media sesi hanya
    teks tempat/media.
  - Kapasitas penuh masuk daftar tunggu berurutan, naik otomatis
    dalam transaksi terkunci baris sesi (`FOR UPDATE`) saat kursi
    kosong (batal/kapasitas naik). Peserta nonaktif di daftar
    tunggu dilewati berpenanda, tetap di antrean.
  - Peringatan bentrok shift (termasuk malam lintas tengah malam;
    non-shift jam TBD berpenanda), sesi lain, dan cuti disetujui
    tidak memblokir: HR mengonfirmasi, peringatan tercatat di
    `conflict_note`. Shift/absensi/cuti tidak diubah.
  - Kehadiran hadir/tidak (massal bisa), nilai opsional 0-100
    hanya peserta hadir, selesai mensyaratkan hadir, belum dicatat
    dibedakan dari tidak hadir. Koreksi sesudah sesi selesai wajib
    beralasan dan masuk riwayat peserta.
  - Sertifikat peserta selesai diunggah HR lewat jalur dokumen
    FR-11 (validasi 10 MB + magic bytes, IS3 private, diblokir
    produksi bila storage belum S3) menjadi dokumen karyawan jenis
    sertifikat dengan `expires_on` dari masa berlaku katalog;
    unggah ulang mengganti versi seri yang sama. Permission yang
    dicek `training.manage`, audit dokumen mencatat aktor HR.
  - Biaya per peserta/total opsional, hanya `training.view`/
    `training.manage`, tidak masuk notifikasi/email/payroll.
  - Notifikasi kategori `pelatihan` satu transaksi dengan
    perubahan bisnisnya; pelaku dilewati; email tanpa nilai,
    biaya, dan alasan pembatalan.
  """

  import Ecto.Query, warn: false

  alias Hris.Accounts.User
  alias Hris.Attendance
  alias Hris.Authorization
  alias Hris.Documents
  alias Hris.Documents.EmployeeDocument
  alias Hris.Employees.{Department, Employee, Position}
  alias Hris.Leave.Request, as: LeaveRequest
  alias Hris.Notifications
  alias Hris.Notifications.{Events, Templates}
  alias Hris.Repo
  alias Hris.Scheduling

  alias Hris.Training.{
    Catalog,
    MandatoryDepartment,
    MandatoryPosition,
    Participant,
    ParticipantHistory,
    Session
  }

  @seat_statuses Participant.seat_statuses()

  ## Permission & akses

  @doc "True bila actor boleh melihat modul pelatihan HR (view atau manage)."
  def can_view?(actor),
    do: Authorization.can?(actor, "training.view") or Authorization.can?(actor, "training.manage")

  @doc "True bila actor boleh mengelola katalog/sesi/peserta/sertifikat."
  def can_manage?(actor), do: Authorization.can?(actor, "training.manage")

  defp ensure_manage(actor) do
    if can_manage?(actor), do: :ok, else: {:error, :unauthorized}
  end

  @doc "Data karyawan terhubung ke akun actor, atau nil."
  def employee_for_actor(%User{id: user_id}), do: Scheduling.employee_for_user(user_id)
  def employee_for_actor(_actor), do: nil

  @doc "Flag menu sidebar: Pelatihan Saya (akun terhubung) + Pelatihan Bawahan (punya bawahan aktif)."
  def menu_flags(%User{status: "aktif"} = user) do
    case employee_for_actor(user) do
      nil ->
        %{employee: false, atasan: false}

      employee ->
        %{
          employee: true,
          atasan:
            Repo.exists?(
              from e in Employee, where: e.supervisor_id == ^employee.id and e.active == true
            )
        }
    end
  end

  def menu_flags(_user), do: %{employee: false, atasan: false}

  @doc """
  Satu fungsi otorisasi per peserta (spesifikasi §9.3): HR
  view/manage semua baris; karyawan hanya baris dirinya; atasan
  hanya baris bawahan langsungnya. Biaya tidak pernah masuk akses
  karyawan/atasan (tidak dirender di layar mereka).
  """
  def access(actor, %Participant{} = participant) do
    employee = participant_employee(participant)
    actor_employee = employee_for_actor(actor)

    %{
      hr: can_view?(actor),
      own: not is_nil(employee) and not is_nil(actor) and employee.user_id == actor.id,
      supervisor:
        not is_nil(employee) and not is_nil(actor_employee) and
          employee.supervisor_id == actor_employee.id
    }
  end

  def can_view_participant?(actor, %Participant{} = participant) do
    access = access(actor, participant)
    access.hr or access.own or access.supervisor
  end

  defp participant_employee(%Participant{employee: %Employee{} = employee}), do: employee
  defp participant_employee(%Participant{employee_id: id}), do: Repo.get(Employee, id)

  ## Katalog

  @doc """
  Daftar katalog. Opsi: `:category`, `:provider_kind`, `:active`
  (boolean), `:search` (judul). Cakupan wajib ter-preload.
  """
  def list_catalogs(opts \\ []) do
    Catalog
    |> filter_catalog_category(Keyword.get(opts, :category))
    |> filter_catalog_provider(Keyword.get(opts, :provider_kind))
    |> filter_catalog_active(Keyword.get(opts, :active))
    |> filter_catalog_search(Keyword.get(opts, :search))
    |> order_by([c], asc: c.title)
    |> preload([:mandatory_departments, :mandatory_positions])
    |> Repo.all()
  end

  defp filter_catalog_category(query, category)
       when category in ~w(keselamatan_k3 teknis_produksi kualitas kepemimpinan administrasi lainnya),
       do: where(query, [c], c.category == ^category)

  defp filter_catalog_category(query, _category), do: query

  defp filter_catalog_provider(query, kind) when kind in ~w(internal eksternal),
    do: where(query, [c], c.provider_kind == ^kind)

  defp filter_catalog_provider(query, _kind), do: query

  defp filter_catalog_active(query, active) when is_boolean(active),
    do: where(query, [c], c.active == ^active)

  defp filter_catalog_active(query, _active), do: query

  defp filter_catalog_search(query, search) when is_binary(search) do
    case String.trim(search) do
      "" -> query
      term -> where(query, [c], ilike(c.title, ^"%#{String.replace(term, ["%", "_"], "")}%"))
    end
  end

  defp filter_catalog_search(query, _search), do: query

  def get_catalog(id) do
    case parse_id(id) do
      nil -> nil
      int -> Catalog |> Repo.get(int) |> preload_catalog()
    end
  end

  def get_catalog!(id),
    do: id |> get_catalog() |> tap(&(&1 || raise(Ecto.NoResultsError, queryable: Catalog)))

  defp preload_catalog(nil), do: nil

  defp preload_catalog(catalog),
    do:
      Repo.preload(catalog, [
        :mandatory_departments,
        :mandatory_positions,
        :created_by,
        :updated_by
      ])

  def change_catalog(%Catalog{} = catalog, attrs \\ %{}), do: Catalog.changeset(catalog, attrs)

  @doc "True bila ada katalog aktif lain berjudul sama persis (peringatan duplikat UI §3.1)."
  def duplicate_active_title?(title, exclude_id \\ nil) when is_binary(title) do
    query =
      from c in Catalog,
        where:
          c.active == true and
            fragment("lower(btrim(?))", c.title) == ^String.downcase(String.trim(title))

    query = if exclude_id, do: where(query, [c], c.id != ^exclude_id), else: query
    Repo.exists?(query)
  end

  @doc """
  Buat katalog + cakupan wajib. Attrs boleh memuat
  `mandatory_department_ids`/`mandatory_position_ids` (daftar id).
  Hanya `training.manage`.
  """
  def create_catalog(actor, attrs) do
    with :ok <- ensure_manage(actor),
         {:ok, scope} <- parse_scope(attrs) do
      Notifications.transact(fn ->
        changeset =
          %Catalog{created_by_id: actor.id, updated_by_id: actor.id}
          |> Catalog.changeset(catalog_attrs(attrs))

        case Repo.insert(changeset) do
          {:ok, catalog} ->
            replace_scope!(catalog, scope)
            {:ok, preload_catalog(catalog)}

          {:error, changeset} ->
            {:error, changeset}
        end
      end)
    end
  end

  def update_catalog(actor, %Catalog{} = catalog, attrs) do
    with :ok <- ensure_manage(actor),
         {:ok, scope} <- parse_scope(attrs, catalog) do
      Notifications.transact(fn ->
        changeset =
          catalog
          |> Catalog.changeset(catalog_attrs(attrs))
          |> Ecto.Changeset.put_change(:updated_by_id, actor.id)

        case Repo.update(changeset) do
          {:ok, updated} ->
            replace_scope!(updated, scope)
            {:ok, preload_catalog(updated)}

          {:error, changeset} ->
            {:error, changeset}
        end
      end)
    end
  end

  @doc "Hapus katalog hanya bila belum punya sesi; yang bersesi dinonaktifkan saja (§3.1)."
  def delete_catalog(actor, %Catalog{} = catalog) do
    with :ok <- ensure_manage(actor) do
      if Repo.exists?(from s in Session, where: s.catalog_id == ^catalog.id) do
        {:error, :catalog_has_sessions}
      else
        Repo.delete(catalog)
      end
    end
  end

  def catalog_session_count(catalog_id) do
    Repo.aggregate(from(s in Session, where: s.catalog_id == ^catalog_id), :count)
  end

  @doc "Id cakupan wajib katalog: `{department_ids, position_ids}`."
  def scope_ids(%Catalog{} = catalog) do
    catalog = Repo.preload(catalog, [:mandatory_departments, :mandatory_positions])

    {
      Enum.map(catalog.mandatory_departments, & &1.department_id),
      Enum.map(catalog.mandatory_positions, & &1.position_id)
    }
  end

  @doc "Label cakupan wajib untuk UI, mis. \"Semua karyawan aktif\" / \"Departemen: Produksi · Jabatan: Operator\"."
  def scope_label(%Catalog{is_mandatory: false}), do: "Tidak wajib"

  def scope_label(%Catalog{} = catalog) do
    {department_ids, position_ids} = scope_ids(catalog)

    if department_ids == [] and position_ids == [] do
      "Semua karyawan aktif"
    else
      parts =
        []
        |> add_scope_part("Departemen", Department, department_ids)
        |> add_scope_part("Jabatan", Position, position_ids)

      Enum.join(parts, " · ")
    end
  end

  defp add_scope_part(parts, _label, _schema, []), do: parts

  defp add_scope_part(parts, label, schema, ids) do
    names =
      Repo.all(from r in schema, where: r.id in ^ids, order_by: [asc: r.name], select: r.name)

    parts ++ ["#{label}: #{Enum.join(names, ", ")}"]
  end

  defp catalog_attrs(attrs) do
    attrs
    |> stringify_keys()
    |> Map.take(~w(title category provider_kind provider_name description
                   has_certificate certificate_validity_months is_mandatory active))
  end

  # Cakupan dari attrs; kunci tidak ada = pertahankan cakupan lama
  # (update) / kosong (create). Id tidak dikenal = error jelas.
  defp parse_scope(attrs, catalog \\ nil) do
    attrs = stringify_keys(attrs)

    with {:ok, department_ids} <-
           parse_scope_ids(attrs, "mandatory_department_ids", Department, catalog, :departments),
         {:ok, position_ids} <-
           parse_scope_ids(attrs, "mandatory_position_ids", Position, catalog, :positions) do
      {:ok, {department_ids, position_ids}}
    end
  end

  defp parse_scope_ids(attrs, key, schema, catalog, which) do
    case Map.fetch(attrs, key) do
      :error ->
        if catalog do
          {department_ids, position_ids} = scope_ids(catalog)
          {:ok, if(which == :departments, do: department_ids, else: position_ids)}
        else
          {:ok, []}
        end

      {:ok, values} ->
        ids =
          values
          |> List.wrap()
          |> Enum.map(&parse_id/1)
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq()

        existing =
          Repo.one(from r in schema, where: r.id in ^ids, select: count(r.id))

        if existing == length(ids), do: {:ok, ids}, else: {:error, :invalid_scope}
    end
  end

  defp replace_scope!(catalog, {department_ids, position_ids}) do
    Repo.delete_all(from r in MandatoryDepartment, where: r.catalog_id == ^catalog.id)
    Repo.delete_all(from r in MandatoryPosition, where: r.catalog_id == ^catalog.id)

    for department_id <- department_ids do
      {:ok, _} =
        %MandatoryDepartment{}
        |> MandatoryDepartment.changeset(%{catalog_id: catalog.id, department_id: department_id})
        |> Repo.insert()
    end

    for position_id <- position_ids do
      {:ok, _} =
        %MandatoryPosition{}
        |> MandatoryPosition.changeset(%{catalog_id: catalog.id, position_id: position_id})
        |> Repo.insert()
    end

    :ok
  end

  ## Sesi

  @doc """
  Daftar sesi. Opsi: `:catalog_id`, `:status`, `:category`,
  `:upcoming_only` (belum selesai/dibatalkan, mulai >= sekarang
  dikurangi jendela berjalan), `:limit`. Terurut mulai terdekat.
  """
  def list_sessions(opts \\ []) do
    Session
    |> filter_session_catalog(Keyword.get(opts, :catalog_id))
    |> filter_session_status(Keyword.get(opts, :status))
    |> filter_session_category(Keyword.get(opts, :category))
    |> filter_session_upcoming(Keyword.get(opts, :upcoming_only, false))
    |> order_by([s], asc: s.starts_at, asc: s.id)
    |> limit_sessions(Keyword.get(opts, :limit))
    |> preload([:catalog, :trainer_employee])
    |> Repo.all()
  end

  defp filter_session_catalog(query, catalog_id) do
    case parse_id(catalog_id) do
      nil -> query
      id -> where(query, [s], s.catalog_id == ^id)
    end
  end

  defp filter_session_status(query, status)
       when status in ~w(terjadwal berjalan selesai dibatalkan),
       do: where(query, [s], s.status == ^status)

  defp filter_session_status(query, _status), do: query

  defp filter_session_category(query, category)
       when category in ~w(keselamatan_k3 teknis_produksi kualitas kepemimpinan administrasi lainnya) do
    query
    |> join(:inner, [s], c in Catalog, on: c.id == s.catalog_id)
    |> where([_s, c], c.category == ^category)
  end

  defp filter_session_category(query, _category), do: query

  defp filter_session_upcoming(query, true) do
    now = Attendance.utc_now()
    where(query, [s], s.status in ["terjadwal", "berjalan"] and s.ends_at > ^now)
  end

  defp filter_session_upcoming(query, _false), do: query

  defp limit_sessions(query, limit) when is_integer(limit) and limit > 0, do: limit(query, ^limit)
  defp limit_sessions(query, _limit), do: query

  def get_session(id) do
    case parse_id(id) do
      nil -> nil
      int -> Session |> Repo.get(int) |> preload_session()
    end
  end

  def get_session!(id),
    do: id |> get_session() |> tap(&(&1 || raise(Ecto.NoResultsError, queryable: Session)))

  defp preload_session(nil), do: nil

  defp preload_session(session),
    do: Repo.preload(session, [:catalog, :trainer_employee, :created_by, :updated_by])

  def change_session(%Session{} = session, attrs \\ %{}), do: Session.changeset(session, attrs)

  @doc "Buat sesi dari katalog aktif. Hanya `training.manage`."
  def create_session(actor, attrs) do
    attrs = session_attrs(attrs)

    with :ok <- ensure_manage(actor),
         {:ok, catalog} <- fetch_active_catalog(attrs["catalog_id"]) do
      %Session{created_by_id: actor.id, updated_by_id: actor.id, catalog_id: catalog.id}
      |> Session.changeset(attrs)
      |> Repo.insert()
      |> case do
        {:ok, session} -> {:ok, preload_session(session)}
        {:error, changeset} -> {:error, changeset}
      end
    end
  end

  defp fetch_active_catalog(catalog_id) do
    case get_catalog(catalog_id) do
      nil -> {:error, :catalog_not_found}
      %Catalog{active: false} -> {:error, :catalog_inactive}
      %Catalog{} = catalog -> {:ok, catalog}
    end
  end

  @doc """
  Ubah sesi terjadwal/berjalan. Kapasitas tidak boleh turun di
  bawah jumlah terdaftar; kapasitas naik mempromosikan daftar
  tunggu dalam transaksi yang sama. Perubahan jadwal/tempat
  sesudah ada peserta mengabari peserta terdaftar + daftar tunggu.
  Katalog sesi tidak bisa diganti.
  """
  def update_session(actor, %Session{} = session, attrs) do
    attrs = session_attrs(attrs)

    with :ok <- ensure_manage(actor) do
      Notifications.transact(fn ->
        locked = lock_session!(session.id)

        cond do
          locked.status in ["selesai", "dibatalkan"] ->
            {:error, :session_closed}

          attrs["catalog_id"] not in [nil, "", locked.catalog_id, to_string(locked.catalog_id)] ->
            {:error, :catalog_locked}

          true ->
            changeset =
              locked
              |> Session.changeset(Map.delete(attrs, "catalog_id"))
              |> Ecto.Changeset.put_change(:updated_by_id, actor.id)

            capacity = Ecto.Changeset.get_field(changeset, :capacity)
            seat_count = seat_count(locked.id)
            trainer_id = Ecto.Changeset.get_field(changeset, :trainer_employee_id)

            cond do
              is_integer(capacity) and capacity < seat_count ->
                {:error, :capacity_below_registered}

              trainer_id && active_participant?(locked.id, trainer_id) ->
                {:error, :trainer_cannot_be_participant}

              true ->
                case Repo.update(changeset) do
                  {:ok, updated} ->
                    updated = preload_session(updated)
                    notify_session_changed(actor, locked, updated)
                    promote_waitlist(updated, actor)
                    {:ok, preload_session(updated)}

                  {:error, changeset} ->
                    {:error, changeset}
                end
            end
        end
      end)
    end
  end

  @doc "Tandai sesi berjalan (manual HR, §4.2)."
  def start_session(actor, %Session{} = session) do
    transition_session(actor, session, ["terjadwal"], "berjalan")
  end

  @doc "Tandai sesi selesai; peserta belum dicatat tetap berpenanda, tidak dianggap tidak hadir."
  def complete_session(actor, %Session{} = session) do
    transition_session(actor, session, ["terjadwal", "berjalan"], "selesai")
  end

  defp transition_session(actor, session, from_statuses, to_status) do
    with :ok <- ensure_manage(actor) do
      Notifications.transact(fn ->
        locked = lock_session!(session.id)

        if locked.status in from_statuses do
          {:ok, updated} =
            locked
            |> Ecto.Changeset.change(status: to_status, updated_by_id: actor.id)
            |> Repo.update()

          {:ok, preload_session(updated)}
        else
          {:error, :invalid_transition}
        end
      end)
    end
  end

  @doc """
  Batalkan sesi beralasan (dari terjadwal/berjalan). Peserta
  terdaftar + daftar tunggu menjadi `dibatalkan_sesi` dan berkabar
  (atasan peserta terdaftar ikut); alasan tidak masuk email.
  Sesi dibatalkan tidak bisa dihidupkan kembali.
  """
  def cancel_session(actor, %Session{} = session, reason) do
    reason = trim(reason)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_reason(reason) do
      Notifications.transact(fn ->
        locked = lock_session!(session.id)

        if locked.status in ["terjadwal", "berjalan"] do
          now = Attendance.utc_now()

          {:ok, cancelled} =
            locked
            |> Ecto.Changeset.change(
              status: "dibatalkan",
              cancelled_reason: reason,
              cancelled_by_id: actor.id,
              cancelled_at: now,
              updated_by_id: actor.id
            )
            |> Repo.update()

          cancelled = preload_session(cancelled)

          participants =
            Repo.all(
              from p in Participant,
                where: p.session_id == ^locked.id and p.status in ["terdaftar", "daftar_tunggu"],
                order_by: [asc: p.registered_at, asc: p.id],
                preload: [:employee]
            )

          Enum.each(participants, fn participant ->
            {:ok, updated} =
              participant
              |> Participant.changeset(%{
                status: "dibatalkan_sesi",
                cancelled_reason: reason,
                cancelled_by_id: actor.id,
                cancelled_at: now
              })
              |> Repo.update()

            record_history!(updated, "dibatalkan_sesi", participant.status, actor, reason: reason)

            notify_participant_event(
              actor,
              %{updated | employee: participant.employee},
              cancelled,
              :session_cancelled,
              supervisor: participant.status == "terdaftar"
            )
          end)

          {:ok, cancelled}
        else
          {:error, :invalid_transition}
        end
      end)
    end
  end

  defp session_attrs(attrs) do
    attrs
    |> stringify_keys()
    |> Map.take(~w(catalog_id starts_at ends_at location trainer_employee_id
                   trainer_name capacity cost_per_participant total_cost))
    |> normalize_blank_numbers(~w(trainer_employee_id cost_per_participant total_cost))
  end

  defp normalize_blank_numbers(attrs, keys) do
    Enum.reduce(keys, attrs, fn key, acc ->
      if Map.get(acc, key) == "", do: Map.put(acc, key, nil), else: acc
    end)
  end

  defp lock_session!(session_id) do
    Repo.one!(
      from s in Session,
        where: s.id == ^session_id,
        lock: "FOR UPDATE",
        preload: [:catalog, :trainer_employee]
    )
  end

  defp seat_count(session_id) do
    Repo.aggregate(
      from(p in Participant,
        where: p.session_id == ^session_id and p.status in ^@seat_statuses
      ),
      :count
    )
  end

  defp active_participant?(session_id, employee_id) do
    Repo.exists?(
      from p in Participant,
        where:
          p.session_id == ^session_id and p.employee_id == ^employee_id and
            p.status not in ["batal", "dibatalkan_sesi"]
    )
  end

  @doc "Hitungan peserta per sesi: `%{session_id => %{seat, waitlist, hadir, selesai, belum_dicatat, batal}}`."
  def participant_counts(session_ids) when is_list(session_ids) do
    rows =
      Repo.all(
        from p in Participant,
          where: p.session_id in ^session_ids,
          group_by: [p.session_id, p.status],
          select: {p.session_id, p.status, count(p.id)}
      )

    Enum.reduce(rows, %{}, fn {session_id, status, count}, acc ->
      counts =
        Map.get(acc, session_id, %{
          seat: 0,
          waitlist: 0,
          hadir: 0,
          selesai: 0,
          belum_dicatat: 0,
          batal: 0
        })

      counts =
        cond do
          status in @seat_statuses -> %{counts | seat: counts.seat + count}
          status == "daftar_tunggu" -> %{counts | waitlist: counts.waitlist + count}
          true -> %{counts | batal: counts.batal + count}
        end

      counts =
        cond do
          status in ["hadir", "selesai", "tidak_selesai"] ->
            %{counts | hadir: counts.hadir + count}

          true ->
            counts
        end

      counts =
        if status == "selesai", do: %{counts | selesai: counts.selesai + count}, else: counts

      counts =
        if status == "terdaftar",
          do: %{counts | belum_dicatat: counts.belum_dicatat + count},
          else: counts

      Map.put(acc, session_id, counts)
    end)
  end

  def participant_counts(session_id) when is_integer(session_id) do
    session_id
    |> List.wrap()
    |> participant_counts()
    |> Map.get(session_id, %{
      seat: 0,
      waitlist: 0,
      hadir: 0,
      selesai: 0,
      belum_dicatat: 0,
      batal: 0
    })
  end

  ## Peserta: baca

  @doc "Semua peserta satu sesi (termasuk batal), karyawan + sertifikat + riwayat ter-preload."
  def list_participants(session_id) do
    Repo.all(
      from p in Participant,
        where: p.session_id == ^session_id,
        order_by: [asc: p.registered_at, asc: p.id],
        preload: [
          employee: [:department, :position, :supervisor],
          certificate_document: [],
          history: [:actor]
        ]
    )
  end

  def get_participant(id) do
    case parse_id(id) do
      nil ->
        nil

      int ->
        Participant
        |> Repo.get(int)
        |> preload_participant()
    end
  end

  defp preload_participant(nil), do: nil

  defp preload_participant(participant) do
    Repo.preload(participant,
      session: [:catalog, :trainer_employee],
      employee: [:department, :position, :supervisor],
      certificate_document: [],
      history: [:actor]
    )
  end

  @doc "Posisi antrean daftar tunggu saat ini (1 = terdepan), nil bila bukan daftar tunggu."
  def waitlist_rank(%Participant{status: "daftar_tunggu"} = participant) do
    Repo.aggregate(
      from(p in Participant,
        where:
          p.session_id == ^participant.session_id and p.status == "daftar_tunggu" and
            (p.registered_at < ^participant.registered_at or
               (p.registered_at == ^participant.registered_at and p.id <= ^participant.id))
      ),
      :count
    )
  end

  def waitlist_rank(%Participant{}), do: nil

  @doc "Peserta milik karyawan (Pelatihan Saya): mendatang dulu lalu riwayat, difilter di query."
  def my_participants(employee_id) do
    Repo.all(
      from p in Participant,
        join: s in Session,
        on: s.id == p.session_id,
        where: p.employee_id == ^employee_id,
        order_by: [desc: s.starts_at, desc: p.id],
        preload: [session: [:catalog], employee: [], certificate_document: []]
    )
  end

  @doc "Peserta bawahan langsung atasan (Pelatihan Bawahan), difilter di query."
  def subordinate_participants(supervisor_employee_id) do
    Repo.all(
      from p in Participant,
        join: s in Session,
        on: s.id == p.session_id,
        join: e in Employee,
        on: e.id == p.employee_id,
        where: e.supervisor_id == ^supervisor_employee_id,
        order_by: [desc: s.starts_at, desc: p.id],
        preload: [
          session: [:catalog],
          employee: [:department, :position],
          certificate_document: []
        ]
    )
  end

  ## Peringatan bentrok (§5.4, tidak memblokir)

  @doc """
  Peringatan bentrok pendaftaran karyawan ke sesi: shift yang jamnya
  tumpang tindih (shift malam yang dimulai malam sebelumnya ikut
  diperiksa), non-shift jam TBD, sesi lain yang sudah terdaftar,
  cuti/izin disetujui. Mengembalikan daftar
  `%{kind: :shift | :non_shift_tbd | :session | :leave, message}`.
  Tidak mengubah shift/absensi/cuti apa pun.
  """
  def conflicts_for(employee_id, %Session{} = session) do
    shift_conflicts(employee_id, session) ++
      session_conflicts(employee_id, session) ++
      leave_conflicts(employee_id, session)
  end

  defp session_jakarta_range(session) do
    {Attendance.to_jakarta(session.starts_at), Attendance.to_jakarta(session.ends_at)}
  end

  defp shift_conflicts(employee_id, session) do
    {starts_jakarta, ends_jakarta} = session_jakarta_range(session)
    first_date = starts_jakarta |> NaiveDateTime.to_date() |> Date.add(-1)
    last_date = NaiveDateTime.to_date(ends_jakarta)

    dates = Date.range(first_date, last_date)

    {conflicts, tbd?} =
      Enum.reduce(dates, {[], false}, fn date, {acc, tbd} ->
        case Scheduling.assignment_for_employee_on(employee_id, date) do
          nil ->
            {acc, tbd}

          %{shift: shift} ->
            cond do
              is_nil(shift.start_time) or is_nil(shift.end_time) ->
                # Non-shift jam TBD hanya relevan pada tanggal sesi,
                # bukan tanggal sebelum (penjaga shift malam).
                if Date.compare(date, NaiveDateTime.to_date(starts_jakarta)) == :lt do
                  {acc, tbd}
                else
                  {acc, true}
                end

              true ->
                shift_start = NaiveDateTime.new!(date, shift.start_time)

                shift_end =
                  if Scheduling.Shift.crosses_midnight?(shift) do
                    NaiveDateTime.new!(Date.add(date, 1), shift.end_time)
                  else
                    NaiveDateTime.new!(date, shift.end_time)
                  end

                if overlap?(starts_jakarta, ends_jakarta, shift_start, shift_end) do
                  message =
                    "Bentrok shift #{shift.name} (#{Scheduling.Shift.hours_label(shift)}) " <>
                      "tanggal #{Templates.format_date_short(date)}"

                  {acc ++ [%{kind: :shift, message: message}], tbd}
                else
                  {acc, tbd}
                end
            end
        end
      end)

    conflicts =
      Enum.uniq_by(conflicts, & &1.message)

    if tbd? do
      conflicts ++
        [%{kind: :non_shift_tbd, message: "Jam kerja non-shift belum diketahui (TBD)"}]
    else
      conflicts
    end
  end

  defp session_conflicts(employee_id, session) do
    Repo.all(
      from p in Participant,
        join: s in Session,
        on: s.id == p.session_id,
        join: c in Catalog,
        on: c.id == s.catalog_id,
        where:
          p.employee_id == ^employee_id and p.session_id != ^session.id and
            p.status in ^@seat_statuses and s.status in ["terjadwal", "berjalan"] and
            s.starts_at < ^session.ends_at and s.ends_at > ^session.starts_at,
        order_by: [asc: s.starts_at],
        select: {c.title, s.starts_at}
    )
    |> Enum.map(fn {title, starts_at} ->
      %{
        kind: :session,
        message: "Sudah terdaftar di sesi lain: #{title} (#{format_datetime(starts_at)} WIB)"
      }
    end)
  end

  defp leave_conflicts(employee_id, session) do
    {starts_jakarta, ends_jakarta} = session_jakarta_range(session)
    first_date = NaiveDateTime.to_date(starts_jakarta)
    last_date = NaiveDateTime.to_date(ends_jakarta)

    Repo.all(
      from r in LeaveRequest,
        where:
          r.employee_id == ^employee_id and r.status == "disetujui" and
            r.start_date <= ^last_date and r.end_date >= ^first_date,
        order_by: [asc: r.start_date]
    )
    |> Enum.map(fn request ->
      %{
        kind: :leave,
        message:
          "#{LeaveRequest.leave_type_label(request.leave_type)} disetujui " <>
            Templates.format_leave_dates(request.start_date, request.end_date)
      }
    end)
  end

  defp overlap?(a_start, a_end, b_start, b_end) do
    NaiveDateTime.compare(a_start, b_end) == :lt and
      NaiveDateTime.compare(b_start, a_end) == :lt
  end

  ## Peserta: pendaftaran, daftar tunggu, pembatalan

  @doc """
  Daftarkan satu karyawan aktif ke sesi (OI-32, hanya
  `training.manage`). Kursi penuh masuk daftar tunggu berurutan.
  Bentrok (§5.4) mengembalikan `{:error, {:conflicts, daftar}}`
  kecuali `confirm_conflicts: true` — peringatan yang dikonfirmasi
  tercatat di `conflict_note`. Seluruh pendaftaran satu sesi
  dikunci baris sesi dalam transaksi.
  """
  def register_participant(actor, %Session{} = session, employee_id, opts \\ []) do
    with :ok <- ensure_manage(actor) do
      Notifications.transact(fn ->
        locked = lock_session!(session.id)
        do_register(actor, locked, employee_id, opts)
      end)
    end
  end

  defp do_register(actor, session, employee_id, opts) do
    employee =
      case parse_id(employee_id) do
        nil -> nil
        id -> Repo.get(Employee, id) |> Repo.preload([:department, :position, :supervisor])
      end

    cond do
      session.status in ["selesai", "dibatalkan"] ->
        {:error, :session_closed}

      is_nil(employee) ->
        {:error, :employee_not_found}

      not employee.active ->
        {:error, :employee_inactive}

      session.trainer_employee_id == employee.id ->
        {:error, :trainer_cannot_be_participant}

      active_participant?(session.id, employee.id) ->
        {:error, :already_registered}

      true ->
        conflicts = conflicts_for(employee.id, session)

        if conflicts != [] and not Keyword.get(opts, :confirm_conflicts, false) do
          {:error, {:conflicts, conflicts}}
        else
          insert_participant(actor, session, employee, conflicts, opts)
        end
    end
  end

  defp insert_participant(actor, session, employee, conflicts, opts) do
    waitlisted? = seat_count(session.id) >= session.capacity
    status = if waitlisted?, do: "daftar_tunggu", else: "terdaftar"

    conflict_note =
      cond do
        conflicts == [] -> nil
        Keyword.get(opts, :conflict_note) -> Keyword.get(opts, :conflict_note)
        true -> Enum.map_join(conflicts, "; ", & &1.message)
      end

    waitlist_position =
      if waitlisted? do
        (Repo.one(
           from p in Participant,
             where: p.session_id == ^session.id,
             select: max(p.waitlist_position)
         ) || 0) + 1
      end

    changeset =
      Participant.changeset(%Participant{}, %{
        session_id: session.id,
        employee_id: employee.id,
        status: status,
        registered_by_id: actor.id,
        registered_at: Attendance.utc_now(),
        waitlist_position: waitlist_position,
        conflict_note: conflict_note,
        note: trim(Keyword.get(opts, :note))
      })

    case Repo.insert(changeset) do
      {:ok, participant} ->
        participant = %{participant | employee: employee, session: session}
        record_history!(participant, status, nil, actor, reason: conflict_note)

        notify_participant_event(
          actor,
          participant,
          session,
          if(waitlisted?, do: :waitlisted, else: :registered),
          supervisor: not waitlisted?
        )

        {:ok, preload_participant(participant)}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Pendaftaran massal banyak karyawan ke satu sesi: transaksi per
  karyawan, hasil per karyawan dilaporkan satu per satu, kegagalan
  satu tidak menggagalkan yang lain (§5.1).
  """
  def register_participants(actor, %Session{} = session, employee_ids, opts \\ [])
      when is_list(employee_ids) do
    ids = employee_ids |> Enum.map(&parse_id/1) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    names =
      Repo.all(from e in Employee, where: e.id in ^ids, select: {e.id, e.name}) |> Map.new()

    Enum.map(ids, fn employee_id ->
      %{
        employee_id: employee_id,
        employee_name: Map.get(names, employee_id, "Karyawan ##{employee_id}"),
        result: register_participant(actor, session, employee_id, opts)
      }
    end)
  end

  @doc "Pendaftaran massal satu departemen (karyawan aktif, urut nama)."
  def register_department(actor, %Session{} = session, department_id, opts \\ []) do
    case parse_id(department_id) && Repo.get(Department, parse_id(department_id)) do
      nil ->
        {:error, :department_not_found}

      %Department{} = department ->
        ids =
          Repo.all(
            from e in Employee,
              where: e.department_id == ^department.id and e.active == true,
              order_by: [asc: e.name],
              select: e.id
          )

        {:ok, register_participants(actor, session, ids, opts)}
    end
  end

  @doc """
  Batalkan pendaftaran peserta (daftar tunggu/terdaftar, sebelum
  sesi selesai) wajib alasan. Kursi kosong mempromosikan daftar
  tunggu dalam transaksi yang sama.
  """
  def cancel_participant(actor, %Participant{} = participant, reason) do
    reason = trim(reason)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_reason(reason) do
      Notifications.transact(fn ->
        session = lock_session!(participant.session_id)
        locked = lock_participant!(participant.id)

        cond do
          session.status in ["selesai", "dibatalkan"] ->
            {:error, :session_closed}

          locked.status not in ["daftar_tunggu", "terdaftar"] ->
            {:error, :participant_not_cancellable}

          true ->
            {:ok, cancelled} =
              locked
              |> Participant.changeset(%{
                status: "batal",
                cancelled_reason: reason,
                cancelled_by_id: actor.id,
                cancelled_at: Attendance.utc_now()
              })
              |> Repo.update()

            cancelled = preload_participant(cancelled)
            record_history!(cancelled, "batal", locked.status, actor, reason: reason)

            notify_participant_event(actor, cancelled, session, :registration_cancelled,
              supervisor: true
            )

            if locked.status == "terdaftar", do: promote_waitlist(session, actor)

            {:ok, cancelled}
        end
      end)
    end
  end

  # Promosi otomatis berurutan selama kursi kosong. Peserta yang
  # kini nonaktif dilewati (tetap di daftar tunggu berpenanda
  # "Karyawan nonaktif" di UI) supaya urutan tidak hilang diam-diam.
  defp promote_waitlist(session, actor) do
    if seat_count(session.id) < session.capacity do
      candidate =
        Repo.one(
          from p in Participant,
            join: e in Employee,
            on: e.id == p.employee_id,
            where:
              p.session_id == ^session.id and p.status == "daftar_tunggu" and
                e.active == true,
            order_by: [asc: p.registered_at, asc: p.id],
            limit: 1,
            preload: [employee: [:department, :position, :supervisor]]
        )

      if candidate do
        {:ok, promoted} =
          candidate
          |> Participant.changeset(%{status: "terdaftar"})
          |> Repo.update()

        promoted = %{promoted | employee: candidate.employee, session: session}
        record_history!(promoted, "naik_daftar_tunggu", "daftar_tunggu", actor)
        notify_participant_event(actor, promoted, session, :promoted, supervisor: true)
        promote_waitlist(session, actor)
      else
        :ok
      end
    else
      :ok
    end
  end

  defp lock_participant!(participant_id) do
    Repo.one!(from p in Participant, where: p.id == ^participant_id, lock: "FOR UPDATE")
  end

  ## Kehadiran, nilai, penyelesaian (§6)

  @doc """
  Catat kehadiran peserta terdaftar: `"hadir"`, `"tidak_hadir"`,
  atau `nil` (kembali belum dicatat). Opsi `:score` (integer
  0-100/nil, hanya hadir) dan `:reason` (wajib untuk koreksi
  sesudah sesi selesai). Mengubah hadir menjadi tidak hadir pada
  peserta yang sudah dicatat penyelesaiannya ditolak — tangani
  penyelesaian/sertifikat dulu (§6.1).
  """
  def record_attendance(actor, %Participant{} = participant, attendance, opts \\ []) do
    with :ok <- ensure_manage(actor) do
      Notifications.transact(fn ->
        session = lock_session!(participant.session_id)
        locked = lock_participant!(participant.id)
        do_record_attendance(actor, session, locked, attendance, opts)
      end)
    end
  end

  defp do_record_attendance(actor, session, participant, attendance, opts) do
    score_given? = Keyword.has_key?(opts, :score)
    score = Keyword.get(opts, :score)
    reason = trim(Keyword.get(opts, :reason))

    new_score =
      cond do
        attendance != "hadir" -> nil
        score_given? -> score
        true -> participant.score
      end

    cond do
      session.status == "dibatalkan" ->
        {:error, :session_cancelled}

      participant.status not in @seat_statuses ->
        {:error, :participant_not_registered}

      attendance not in ["hadir", "tidak_hadir", nil] ->
        {:error, :invalid_attendance}

      session_not_started?(session) ->
        {:error, :session_not_started}

      attendance != "hadir" and not is_nil(participant.completion) ->
        {:error, :completion_exists}

      score_given? and not is_nil(score) and attendance != "hadir" ->
        {:error, :score_requires_attendance}

      score_given? and not valid_score?(score) ->
        {:error, :invalid_score}

      session.status == "selesai" and is_nil(reason) and
          (attendance != participant.attendance or new_score != participant.score) ->
        {:error, :reason_required}

      attendance == participant.attendance and new_score == participant.score ->
        {:ok, preload_participant(participant)}

      true ->
        new_status = derive_status(attendance, participant.completion)

        {:ok, updated} =
          participant
          |> Participant.changeset(%{
            attendance: attendance,
            score: new_score,
            status: new_status
          })
          |> Repo.update()

        detail =
          "kehadiran: #{Participant.attendance_label(participant.attendance)} → " <>
            "#{Participant.attendance_label(attendance)}" <>
            if(new_score != participant.score,
              do: "; nilai: #{score_label(participant.score)} → #{score_label(new_score)}",
              else: ""
            )

        record_history!(updated, "kehadiran", participant.status, actor,
          detail: detail,
          reason: reason
        )

        {:ok, preload_participant(updated)}
    end
  end

  @doc """
  Kehadiran massal satu sesi: id di `present_ids` hadir, peserta
  terdaftar lain tidak hadir. Hasil per peserta; yang gagal
  (mis. sudah selesai) tidak menggagalkan yang lain.
  """
  def record_attendance_bulk(actor, %Session{} = session, present_ids, opts \\ []) do
    present = present_ids |> Enum.map(&parse_id/1) |> MapSet.new()

    participants =
      Repo.all(
        from p in Participant,
          where: p.session_id == ^session.id and p.status in ^@seat_statuses,
          order_by: [asc: p.registered_at, asc: p.id],
          preload: [:employee]
      )

    Enum.map(participants, fn participant ->
      attendance = if MapSet.member?(present, participant.id), do: "hadir", else: "tidak_hadir"

      %{
        participant_id: participant.id,
        employee_name: participant.employee.name,
        result: record_attendance(actor, participant, attendance, opts)
      }
    end)
  end

  @doc "Catat/ubah nilai peserta hadir (0-100, nil = tidak dinilai)."
  def record_score(actor, %Participant{} = participant, score, opts \\ []) do
    with :ok <- ensure_manage(actor) do
      Notifications.transact(fn ->
        session = lock_session!(participant.session_id)
        locked = lock_participant!(participant.id)
        reason = trim(Keyword.get(opts, :reason))

        cond do
          session.status == "dibatalkan" ->
            {:error, :session_cancelled}

          locked.status not in @seat_statuses ->
            {:error, :participant_not_registered}

          locked.attendance != "hadir" ->
            {:error, :score_requires_attendance}

          not valid_score?(score) ->
            {:error, :invalid_score}

          session.status == "selesai" and is_nil(reason) and score != locked.score ->
            {:error, :reason_required}

          score == locked.score ->
            {:ok, preload_participant(locked)}

          true ->
            {:ok, updated} =
              locked |> Participant.changeset(%{score: score}) |> Repo.update()

            record_history!(updated, "nilai", locked.status, actor,
              detail: "nilai: #{score_label(locked.score)} → #{score_label(score)}",
              reason: reason
            )

            {:ok, preload_participant(updated)}
        end
      end)
    end
  end

  @doc """
  Catat penyelesaian peserta hadir: `"selesai"`, `"tidak_selesai"`
  (alasan opsional tercatat), atau `nil` membatalkan penyelesaian
  (beralasan bila sesi sudah selesai / sertifikat terarsip).
  Selesai mensyaratkan hadir; peserta tidak hadir terbaca tidak
  selesai di laporan tanpa baris penyelesaian. Kabar ke peserta
  hanya hasil akhir, bukan setiap koreksi.
  """
  def record_completion(actor, %Participant{} = participant, completion, opts \\ []) do
    with :ok <- ensure_manage(actor) do
      Notifications.transact(fn ->
        session = lock_session!(participant.session_id)
        locked = lock_participant!(participant.id)
        reason = trim(Keyword.get(opts, :reason))

        cond do
          session.status == "dibatalkan" ->
            {:error, :session_cancelled}

          locked.status not in @seat_statuses ->
            {:error, :participant_not_registered}

          completion not in ["selesai", "tidak_selesai", nil] ->
            {:error, :invalid_completion}

          session_not_started?(session) ->
            {:error, :session_not_started}

          not is_nil(completion) and locked.attendance != "hadir" ->
            {:error, :completion_requires_attendance}

          session.status == "selesai" and is_nil(reason) and completion != locked.completion ->
            {:error, :reason_required}

          is_nil(completion) and not is_nil(locked.certificate_document_id) and is_nil(reason) ->
            {:error, :reason_required}

          completion == locked.completion ->
            {:ok, preload_participant(locked)}

          true ->
            {:ok, updated} =
              locked
              |> Participant.changeset(%{
                completion: completion,
                completion_reason: if(completion == "tidak_selesai", do: reason),
                status: derive_status(locked.attendance, completion)
              })
              |> Repo.update()

            record_history!(updated, "penyelesaian", locked.status, actor,
              detail:
                "penyelesaian: #{Participant.completion_label(locked.completion)} → " <>
                  Participant.completion_label(completion),
              reason: reason
            )

            updated = preload_participant(updated)

            if completion in ["selesai", "tidak_selesai"] do
              notify_participant_event(actor, updated, session, :completion, supervisor: false)
            end

            {:ok, updated}
        end
      end)
    end
  end

  defp derive_status(_attendance, completion) when completion in ["selesai", "tidak_selesai"],
    do: completion

  defp derive_status(attendance, _completion) when attendance in ["hadir", "tidak_hadir"],
    do: attendance

  defp derive_status(_attendance, _completion), do: "terdaftar"

  defp valid_score?(nil), do: true
  defp valid_score?(score), do: is_integer(score) and score >= 0 and score <= 100

  defp score_label(nil), do: "-"
  defp score_label(score), do: to_string(score)

  defp session_not_started?(session) do
    session.status == "terjadwal" and
      DateTime.compare(Attendance.utc_now(), session.starts_at) == :lt
  end

  ## Sertifikat (§6.3)

  @doc "Nilai awal form sertifikat peserta: judul, kedaluwarsa dari masa berlaku katalog, catatan penyelenggara/pemateri."
  def certificate_defaults(%Participant{} = participant) do
    participant = preload_participant(participant)
    catalog = participant.session.catalog
    session = participant.session

    %{
      title:
        "Sertifikat #{catalog.title} — " <>
          Templates.format_date_short(session_end_date(session)),
      expires_on: certificate_expires_on(catalog, session),
      note: certificate_note(catalog, session)
    }
  end

  @doc "Tanggal kedaluwarsa sertifikat: tanggal selesai sesi (Jakarta) + masa berlaku katalog (bulan)."
  def certificate_expires_on(%Catalog{certificate_validity_months: nil}, _session), do: nil

  def certificate_expires_on(%Catalog{certificate_validity_months: months}, %Session{} = session) do
    session |> session_end_date() |> add_months(months)
  end

  defp certificate_note(catalog, session) do
    trainer =
      cond do
        session.trainer_employee -> session.trainer_employee.name
        session.trainer_name -> session.trainer_name
        true -> nil
      end

    parts =
      ["Penyelenggara: #{Catalog.provider_label(catalog)}"] ++
        if(trainer, do: ["Pemateri: #{trainer}"], else: [])

    Enum.join(parts, " · ")
  end

  defp session_end_date(session) do
    session.ends_at |> Attendance.to_jakarta() |> NaiveDateTime.to_date()
  end

  @doc """
  Unggah sertifikat peserta selesai masuk dokumen karyawan jenis
  sertifikat (FR-11). Unggah ulang mengganti versi seri yang sama.
  Metadata dokumen + tautan peserta + riwayat + notifikasi satu
  transaksi; gagal di tengah tidak meninggalkan dokumen/tautan
  yatim dan berkas yatim dibersihkan jalur dokumen.
  """
  def upload_certificate(actor, %Participant{} = participant, attrs, file) do
    with :ok <- ensure_manage(actor) do
      Notifications.transact(fn ->
        session = lock_session!(participant.session_id)
        locked = lock_participant!(participant.id)
        catalog = session.catalog
        employee = Repo.get!(Employee, locked.employee_id)

        cond do
          not catalog.has_certificate ->
            {:error, :catalog_without_certificate}

          locked.completion != "selesai" ->
            {:error, :participant_not_completed}

          true ->
            defaults =
              certificate_defaults(%{locked | session: session, employee: employee})

            doc_attrs = certificate_attrs(attrs, defaults)

            after_insert = fn document ->
              {:ok, updated} =
                locked
                |> Participant.changeset(%{certificate_document_id: document.id})
                |> Repo.update()

              record_history!(updated, "sertifikat", locked.status, actor,
                detail: "sertifikat terarsip sebagai dokumen karyawan ##{document.id}"
              )

              notify_participant_event(
                actor,
                %{updated | employee: employee, session: session},
                session,
                :certificate,
                supervisor: false,
                document: document
              )

              {:ok, updated}
            end

            existing =
              locked.certificate_document_id &&
                Documents.get_document(locked.certificate_document_id)

            result =
              if existing && is_nil(existing.deleted_at) do
                Documents.replace_version_from_training(
                  actor,
                  existing,
                  doc_attrs,
                  file,
                  after_insert
                )
              else
                Documents.upload_from_training(
                  actor,
                  employee,
                  Map.put(doc_attrs, "kind", "sertifikat"),
                  file,
                  after_insert
                )
              end

            case result do
              {:ok, _document} -> {:ok, preload_participant(Repo.get!(Participant, locked.id))}
              {:error, reason} -> {:error, reason}
            end
        end
      end)
    end
  end

  defp certificate_attrs(attrs, defaults) do
    attrs = stringify_keys(attrs || %{})

    title =
      case trim(attrs["title"]) do
        nil -> defaults.title
        title -> title
      end

    expires_on =
      if Map.has_key?(attrs, "expires_on") do
        attrs["expires_on"]
      else
        defaults.expires_on
      end

    note =
      if Map.has_key?(attrs, "note"), do: trim(attrs["note"]), else: defaults.note

    %{"title" => title, "expires_on" => expires_on, "note" => note}
  end

  @doc "Peserta selesai katalog bersertifikat yang sertifikatnya belum terarsip (penanda §6.3)."
  def unarchived_certificates(limit \\ nil) do
    query =
      from p in Participant,
        join: s in Session,
        on: s.id == p.session_id,
        join: c in Catalog,
        on: c.id == s.catalog_id,
        left_join: d in EmployeeDocument,
        on: d.id == p.certificate_document_id,
        left_join: cur in EmployeeDocument,
        on:
          cur.series_id == d.series_id and cur.is_current == true and
            is_nil(cur.deleted_at),
        where: p.completion == "selesai" and c.has_certificate == true and is_nil(cur.id),
        order_by: [asc: s.ends_at, asc: p.id],
        preload: [session: [:catalog], employee: [:department, :position]]

    query = if limit, do: limit(query, ^limit), else: query
    Repo.all(query)
  end

  @doc "True bila peserta selesai bersertifikat tetapi sertifikat belum terarsip berlaku."
  def certificate_unarchived?(%Participant{} = participant, %Catalog{} = catalog) do
    catalog.has_certificate and participant.completion == "selesai" and
      not certificate_archived?(participant)
  end

  @doc "True bila seri dokumen tertaut peserta punya versi berlaku belum terhapus."
  def certificate_archived?(%Participant{} = participant) do
    not is_nil(current_certificate_document(participant))
  end

  @doc """
  Dokumen sertifikat berlaku peserta: versi `is_current` dari seri
  dokumen tertaut (HR bisa mengganti versi lewat jalur dokumen
  FR-11; tautan peserta tetap menunjuk seri yang sama). Nil bila
  belum terarsip / seri terhapus.
  """
  def current_certificate_document(%Participant{certificate_document_id: nil}), do: nil

  def current_certificate_document(%Participant{} = participant) do
    linked =
      case participant.certificate_document do
        %EmployeeDocument{} = document -> document
        _ -> Documents.get_document(participant.certificate_document_id)
      end

    if linked do
      Repo.one(
        from d in EmployeeDocument,
          where:
            d.series_id == ^linked.series_id and d.is_current == true and
              is_nil(d.deleted_at),
          order_by: [desc: d.version],
          limit: 1
      )
    end
  end

  ## Pelatihan wajib & kepatuhan (OI-31 §7)

  @doc """
  Kepatuhan semua katalog wajib aktif pada `today` (Jakarta):
  per katalog jumlah cakupan/patuh/segera kedaluwarsa/belum patuh
  + baris per karyawan cakupan. Definisi patuh §7.2.
  """
  def compliance(today \\ Attendance.jakarta_today()) do
    Catalog
    |> where([c], c.is_mandatory == true and c.active == true)
    |> order_by([c], asc: c.title)
    |> preload([:mandatory_departments, :mandatory_positions])
    |> Repo.all()
    |> Enum.map(&compliance_for_catalog(&1, today))
  end

  def compliance_for_catalog(%Catalog{} = catalog, today \\ Attendance.jakarta_today()) do
    employees = scope_employees(catalog)
    participants_by_employee = completed_participants_by_employee(catalog.id)

    rows =
      Enum.map(employees, fn employee ->
        participants = Map.get(participants_by_employee, employee.id, [])
        status = compliance_status(catalog, participants, today)

        Map.merge(status, %{
          employee: employee,
          catalog: catalog,
          next_session: nil
        })
      end)

    next_session = next_session_for_catalog(catalog.id)
    rows = Enum.map(rows, &Map.put(&1, :next_session, next_session))

    %{
      catalog: catalog,
      scope_count: length(rows),
      compliant_count: Enum.count(rows, &(&1.status in [:patuh, :segera_kedaluwarsa])),
      expiring_soon_count: Enum.count(rows, &(&1.status == :segera_kedaluwarsa)),
      non_compliant_count: Enum.count(rows, &(&1.status == :belum_patuh)),
      rows: Enum.sort_by(rows, &{status_rank(&1.status), &1.employee.name}),
      non_compliant:
        rows |> Enum.filter(&(&1.status == :belum_patuh)) |> Enum.sort_by(& &1.employee.name),
      expiring_soon:
        rows
        |> Enum.filter(&(&1.status == :segera_kedaluwarsa))
        |> Enum.sort_by(& &1.employee.name),
      next_session: next_session
    }
  end

  defp status_rank(:belum_patuh), do: 0
  defp status_rank(:segera_kedaluwarsa), do: 1
  defp status_rank(:patuh), do: 2

  @doc "Status kepatuhan karyawan sendiri untuk katalog wajib cakupannya (Pelatihan Saya)."
  def my_compliance(%Employee{} = employee, today \\ Attendance.jakarta_today()) do
    compliance(today)
    |> Enum.flat_map(fn entry ->
      entry.rows
      |> Enum.filter(&(&1.employee.id == employee.id))
      |> Enum.map(&Map.put(&1, :catalog, entry.catalog))
    end)
  end

  @doc "Bawahan langsung yang belum patuh / segera kedaluwarsa per katalog wajib (Pelatihan Bawahan)."
  def subordinate_compliance(supervisor_employee_id, today \\ Attendance.jakarta_today()) do
    compliance(today)
    |> Enum.map(fn entry ->
      rows =
        Enum.filter(entry.rows, fn row ->
          row.employee.supervisor_id == supervisor_employee_id and
            row.status in [:belum_patuh, :segera_kedaluwarsa]
        end)

      %{catalog: entry.catalog, rows: rows, next_session: entry.next_session}
    end)
    |> Enum.reject(&(&1.rows == []))
  end

  @doc "Sesi terjadwal/berjalan terdekat katalog (tombol daftarkan panel kepatuhan)."
  def next_session_for_catalog(catalog_id, now \\ Attendance.utc_now()) do
    Repo.one(
      from s in Session,
        where:
          s.catalog_id == ^catalog_id and s.status in ["terjadwal", "berjalan"] and
            s.ends_at > ^now,
        order_by: [asc: s.starts_at, asc: s.id],
        limit: 1,
        preload: [:catalog]
    )
  end

  defp scope_employees(catalog) do
    {department_ids, position_ids} = scope_ids(catalog)

    query =
      from e in Employee,
        where: e.active == true,
        order_by: [asc: e.name],
        preload: [:department, :position, :supervisor]

    query =
      if department_ids == [] and position_ids == [] do
        query
      else
        where(
          query,
          [e],
          e.department_id in ^department_ids or e.position_id in ^position_ids
        )
      end

    Repo.all(query)
  end

  defp completed_participants_by_employee(catalog_id) do
    Repo.all(
      from p in Participant,
        join: s in Session,
        on: s.id == p.session_id,
        where: s.catalog_id == ^catalog_id and p.completion == "selesai",
        order_by: [desc: s.ends_at, desc: p.id],
        preload: [session: [], certificate_document: []]
    )
    |> Enum.group_by(& &1.employee_id)
  end

  # Definisi patuh §7.2 dari peserta selesai karyawan pada katalog.
  defp compliance_status(catalog, participants, today) do
    last_completion =
      participants
      |> Enum.map(&session_end_date(&1.session))
      |> Enum.max(Date, fn -> nil end)

    if catalog.has_certificate do
      documents =
        participants
        |> Enum.map(&current_certificate_document/1)
        |> Enum.reject(&is_nil/1)

      valid =
        Enum.filter(
          documents,
          &(is_nil(&1.expires_on) or Date.compare(&1.expires_on, today) != :lt)
        )

      cond do
        Enum.any?(valid, &is_nil(&1.expires_on)) ->
          %{status: :patuh, last_completion: last_completion, certificate_expires_on: nil}

        valid != [] ->
          expires_on = valid |> Enum.map(& &1.expires_on) |> Enum.max(Date)

          %{
            status: if(Date.diff(expires_on, today) <= 30, do: :segera_kedaluwarsa, else: :patuh),
            last_completion: last_completion,
            certificate_expires_on: expires_on
          }

        true ->
          expires_on =
            documents
            |> Enum.map(& &1.expires_on)
            |> Enum.reject(&is_nil/1)
            |> Enum.max(Date, fn -> nil end)

          %{
            status: :belum_patuh,
            last_completion: last_completion,
            certificate_expires_on: expires_on
          }
      end
    else
      cond do
        is_nil(last_completion) ->
          %{status: :belum_patuh, last_completion: nil, certificate_expires_on: nil}

        is_nil(catalog.certificate_validity_months) ->
          %{status: :patuh, last_completion: last_completion, certificate_expires_on: nil}

        true ->
          expires_on = add_months(last_completion, catalog.certificate_validity_months)

          status =
            cond do
              Date.compare(expires_on, today) == :lt -> :belum_patuh
              Date.diff(expires_on, today) <= 30 -> :segera_kedaluwarsa
              true -> :patuh
            end

          %{status: status, last_completion: last_completion, certificate_expires_on: expires_on}
      end
    end
  end

  def compliance_status_label(:patuh), do: "Patuh"
  def compliance_status_label(:segera_kedaluwarsa), do: "Segera kedaluwarsa"
  def compliance_status_label(:belum_patuh), do: "Belum patuh"
  def compliance_status_label(other), do: to_string(other)

  ## Panel dashboard (§11.1)

  @doc """
  Panel Pelatihan dashboard HR (gate `training.view` di pemanggil):
  sesi 30 hari ke depan + hitungan peserta, sesi lewat jadwal
  belum ditutup, sertifikat belum terarsip, katalog wajib dengan
  karyawan belum patuh. Tanpa biaya dan tanpa nilai.
  """
  def dashboard_panel(today \\ Attendance.jakarta_today(), now \\ Attendance.utc_now()) do
    horizon = DateTime.add(now, 30 * 86_400, :second)

    upcoming =
      Repo.all(
        from s in Session,
          where:
            s.status in ["terjadwal", "berjalan"] and s.starts_at <= ^horizon and
              s.ends_at > ^now,
          order_by: [asc: s.starts_at, asc: s.id],
          limit: 5,
          preload: [:catalog]
      )

    overdue_query =
      from s in Session,
        where: s.status in ["terjadwal", "berjalan"] and s.ends_at <= ^now,
        order_by: [asc: s.ends_at, asc: s.id],
        preload: [:catalog]

    overdue = Repo.all(limit(overdue_query, 5))
    unarchived = unarchived_certificates()

    mandatory =
      compliance(today)
      |> Enum.filter(&(&1.non_compliant_count > 0))
      |> Enum.map(&%{catalog: &1.catalog, non_compliant_count: &1.non_compliant_count})

    %{
      upcoming: upcoming,
      upcoming_counts: participant_counts(Enum.map(upcoming, & &1.id)),
      overdue: overdue,
      overdue_count: Repo.aggregate(overdue_query, :count),
      unarchived: Enum.take(unarchived, 5),
      unarchived_count: length(unarchived),
      mandatory: mandatory
    }
  end

  ## Pengingat worker Reminders (§7.3, §10)

  @doc """
  Pengingat sesi H-3/H-1 ke peserta terdaftar (bukan daftar
  tunggu, bukan sesi batal/selesai). Jendela bucket: H-3 untuk
  2-3 hari lagi, H-1 untuk 0-1 hari lagi, dedupe per peserta +
  jarak + jadwal mulai supaya worker mati sehari tidak
  menghilangkan pengingat dan jadwal berubah mengingatkan ulang.
  """
  def send_session_reminders(today \\ Attendance.jakarta_today()) do
    horizon =
      today
      |> Date.add(4)
      |> NaiveDateTime.new!(~T[00:00:00])
      |> Attendance.jakarta_to_utc()

    sessions =
      Repo.all(
        from s in Session,
          where: s.status in ["terjadwal", "berjalan"] and s.starts_at < ^horizon,
          order_by: [asc: s.starts_at],
          preload: [:catalog]
      )

    results =
      Enum.flat_map(sessions, fn session ->
        start_date = session.starts_at |> Attendance.to_jakarta() |> NaiveDateTime.to_date()
        days = Date.diff(start_date, today)

        bucket =
          cond do
            days in 2..3 -> "h3"
            days in 0..1 -> "h1"
            true -> nil
          end

        if bucket do
          participants =
            Repo.all(
              from p in Participant,
                where: p.session_id == ^session.id and p.status == "terdaftar",
                preload: [:employee]
            )

          Enum.map(participants, fn participant ->
            notify_participant_event(nil, participant, session, :reminder,
              supervisor: false,
              bucket: bucket
            )
          end)
        else
          []
        end
      end)

    Notifications.merge_results(results)
  end

  @doc """
  Ringkasan kepatuhan pelatihan wajib maks 1x/minggu/katalog
  (dedupe per katalog + minggu ISO): pemegang `training.view` dan
  atasan karyawan belum patuh (ringkasan bawahannya). Tanpa nama
  karyawan di isi kabar/email.
  """
  def send_compliance_summaries(today \\ Attendance.jakarta_today()) do
    {iso_year, iso_week} = :calendar.iso_week_number(Date.to_erl(today))
    week_key = "#{iso_year}-W#{iso_week}"

    results =
      compliance(today)
      |> Enum.filter(&(&1.non_compliant_count > 0))
      |> Enum.flat_map(fn entry ->
        catalog = entry.catalog
        dedupe_key = "training_compliance:#{catalog.id}:#{week_key}"

        hr_attrs = %{
          event_type: "training_compliance_summary",
          category: "pelatihan",
          title: "Kepatuhan pelatihan wajib",
          body:
            "#{entry.non_compliant_count} karyawan belum memenuhi pelatihan wajib " <>
              "#{catalog.title}. Lihat panel Kepatuhan Pelatihan Wajib untuk rinciannya.",
          path: "/hr/pelatihan/kepatuhan",
          entity_type: "training_catalog",
          entity_id: catalog.id,
          dedupe_key: dedupe_key
        }

        hr_result = Events.notify_permission_holders("training.view", hr_attrs)

        supervisor_results =
          entry.non_compliant
          |> Enum.group_by(& &1.employee.supervisor_id)
          |> Enum.reject(fn {supervisor_id, _rows} -> is_nil(supervisor_id) end)
          |> Enum.map(fn {supervisor_id, rows} ->
            attrs = %{
              hr_attrs
              | body:
                  "#{length(rows)} bawahan Anda belum memenuhi pelatihan wajib " <>
                    "#{catalog.title}. Lihat Pelatihan Bawahan untuk rinciannya.",
                path: "/atasan/pelatihan"
            }

            case Notifications.active_user_id_for_employee(supervisor_id) do
              nil ->
                %{
                  created: 0,
                  skipped_duplicate: 0,
                  skipped_inactive: 0,
                  skipped_without_account: 1
                }

              user_id ->
                {:ok, result} = Notifications.notify([user_id], attrs)
                Map.put(result, :skipped_without_account, 0)
            end
          end)

        [hr_result | supervisor_results]
      end)

    Notifications.merge_results(results)
  end

  ## Laporan (§11.2, dipakai Hris.Reports)

  @doc "Baris laporan sesi: `%{session, counts}` sesuai filter tanggal Jakarta/katalog/kategori/status."
  def report_sessions(filters) do
    sessions =
      Session
      |> report_session_filters(filters)
      |> order_by([s], asc: s.starts_at, asc: s.id)
      |> limit(50_001)
      |> preload([:catalog, :trainer_employee])
      |> Repo.all()

    counts = participant_counts(Enum.map(sessions, & &1.id))

    Enum.map(sessions, fn session ->
      %{session: session, counts: Map.get(counts, session.id, empty_counts())}
    end)
  end

  @doc "Baris laporan peserta sesuai filter sesi + departemen/status peserta."
  def report_participants(filters) do
    query =
      from p in Participant,
        join: s in Session,
        on: s.id == p.session_id,
        join: c in Catalog,
        on: c.id == s.catalog_id,
        join: e in Employee,
        on: e.id == p.employee_id,
        order_by: [asc: s.starts_at, asc: e.name, asc: p.id],
        limit: 50_001,
        preload: [
          session: [:catalog],
          employee: [:department, :position],
          certificate_document: []
        ]

    query
    |> report_participant_filters(filters)
    |> Repo.all()
  end

  defp empty_counts,
    do: %{seat: 0, waitlist: 0, hadir: 0, selesai: 0, belum_dicatat: 0, batal: 0}

  defp report_session_filters(query, filters) do
    query
    |> filter_report_dates(filters)
    |> filter_session_catalog(filters[:catalog_id])
    |> filter_session_status(filters[:session_status])
    |> filter_session_category(filters[:category])
  end

  defp report_participant_filters(query, filters) do
    query = filter_report_participant_dates(query, filters)

    query =
      case parse_id(filters[:catalog_id]) do
        nil -> query
        id -> where(query, [_p, s, _c, _e], s.catalog_id == ^id)
      end

    query =
      if filters[:category] in Catalog.categories() do
        where(query, [_p, _s, c, _e], c.category == ^filters[:category])
      else
        query
      end

    query =
      if filters[:session_status] in Session.statuses() do
        where(query, [_p, s, _c, _e], s.status == ^filters[:session_status])
      else
        query
      end

    query =
      case parse_id(filters[:department_id]) do
        nil -> query
        id -> where(query, [_p, _s, _c, e], e.department_id == ^id)
      end

    if filters[:participant_status] in Participant.statuses() do
      where(query, [p, _s, _c, _e], p.status == ^filters[:participant_status])
    else
      query
    end
  end

  defp filter_report_dates(query, filters) do
    {from_utc, to_utc} = report_date_bounds(filters)
    where(query, [s], s.starts_at >= ^from_utc and s.starts_at < ^to_utc)
  end

  defp filter_report_participant_dates(query, filters) do
    {from_utc, to_utc} = report_date_bounds(filters)
    where(query, [_p, s, _c, _e], s.starts_at >= ^from_utc and s.starts_at < ^to_utc)
  end

  defp report_date_bounds(filters) do
    from_utc =
      filters.date_from
      |> NaiveDateTime.new!(~T[00:00:00])
      |> Attendance.jakarta_to_utc()

    to_utc =
      filters.date_to
      |> Date.add(1)
      |> NaiveDateTime.new!(~T[00:00:00])
      |> Attendance.jakarta_to_utc()

    {from_utc, to_utc}
  end

  ## Notifikasi kategori pelatihan (§10)

  # Satu pintu kabar peserta: isi tanpa nilai/biaya/alasan, pelaku
  # dilewati, peserta tanpa akun dilewati terhitung, atasan hanya
  # bila opts supervisor: true. Dipanggil di dalam transaksi bisnis.
  defp notify_participant_event(actor, participant, session, event, opts) do
    employee = participant_employee(participant)
    catalog = session.catalog
    actor_id = actor && actor.id

    {event_type, title, participant_body, supervisor_body, path, dedupe_key} =
      event_content(event, participant, session, catalog, employee, opts)

    base = %{
      event_type: event_type,
      category: "pelatihan",
      title: title,
      path: path,
      entity_type: "training_participant",
      entity_id: participant.id,
      dedupe_key: dedupe_key
    }

    {:ok, participant_result} =
      Notifications.notify_employee(
        employee.id,
        Map.put(base, :body, participant_body),
        exclude_user_ids: [actor_id]
      )

    supervisor_result =
      if Keyword.get(opts, :supervisor, false) and employee.supervisor_id do
        case Notifications.active_user_id_for_employee(employee.supervisor_id) do
          nil ->
            %{
              created: 0,
              skipped_duplicate: 0,
              skipped_inactive: 0,
              skipped_without_account: 1
            }

          user_id when user_id == actor_id ->
            %{
              created: 0,
              skipped_duplicate: 0,
              skipped_inactive: 0,
              skipped_without_account: 0
            }

          user_id ->
            {:ok, result} =
              Notifications.notify(
                [user_id],
                base
                |> Map.put(:body, supervisor_body)
                |> Map.put(:path, "/atasan/pelatihan")
              )

            Map.put(result, :skipped_without_account, 0)
        end
      else
        %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
      end

    Notifications.merge_results([participant_result, supervisor_result])
  end

  defp event_content(event, participant, session, catalog, employee, opts) do
    when_text =
      "pelatihan #{catalog.title} pada #{format_datetime(session.starts_at)} WIB " <>
        "di #{session.location}"

    case event do
      :registered ->
        {"training_registered", "Terdaftar pelatihan", "Anda terdaftar mengikuti #{when_text}.",
         "#{employee.name} terdaftar mengikuti #{when_text}.", "/pelatihan-saya",
         "training_registered:#{participant.id}"}

      :waitlisted ->
        rank = waitlist_rank(participant) || participant.waitlist_position

        {"training_waitlisted", "Daftar tunggu pelatihan",
         "Anda masuk daftar tunggu urutan ke-#{rank} untuk #{when_text}. " <>
           "Anda akan dikabari bila kursi tersedia.", nil, "/pelatihan-saya",
         "training_waitlisted:#{participant.id}"}

      :promoted ->
        {"training_promoted", "Naik dari daftar tunggu pelatihan",
         "Kursi tersedia: Anda kini terdaftar mengikuti #{when_text}.",
         "#{employee.name} naik dari daftar tunggu dan terdaftar mengikuti #{when_text}.",
         "/pelatihan-saya", "training_promoted:#{participant.id}"}

      :registration_cancelled ->
        {"training_registration_cancelled", "Pendaftaran pelatihan dibatalkan",
         "Pendaftaran Anda pada #{when_text} dibatalkan HR. Hubungi HR untuk keterangan.",
         "Pendaftaran #{employee.name} pada #{when_text} dibatalkan HR.", "/pelatihan-saya",
         "training_registration_cancelled:#{participant.id}"}

      :session_changed ->
        {"training_session_changed", "Jadwal pelatihan diubah",
         "Jadwal/tempat #{when_text} diubah HR. Periksa Pelatihan Saya untuk jadwal terbaru.",
         nil, "/pelatihan-saya",
         "training_session_changed:#{participant.id}:#{System.unique_integer([:positive])}"}

      :session_cancelled ->
        {"training_session_cancelled", "Sesi pelatihan dibatalkan",
         "Sesi #{when_text} dibatalkan HR. Hubungi HR untuk keterangan.",
         "Sesi #{when_text} yang diikuti #{employee.name} dibatalkan HR.", "/pelatihan-saya",
         "training_session_cancelled:#{participant.id}"}

      :reminder ->
        {"training_session_reminder", "Pengingat pelatihan", "Pengingat: #{when_text}.", nil,
         "/pelatihan-saya",
         "training_reminder:#{participant.id}:#{opts[:bucket]}:#{DateTime.to_unix(session.starts_at)}"}

      :completion ->
        result =
          if participant.completion == "selesai",
            do: "dinyatakan selesai",
            else: "dinyatakan tidak selesai"

        {"training_completion_recorded", "Hasil pelatihan dicatat",
         "Anda #{result} mengikuti pelatihan #{catalog.title}.", nil, "/pelatihan-saya",
         "training_completion:#{participant.id}:#{participant.completion}"}

      :certificate ->
        document = Keyword.fetch!(opts, :document)

        {"training_certificate_archived", "Sertifikat pelatihan terarsip",
         "Sertifikat pelatihan #{catalog.title} sudah terarsip di Dokumen Saya.", nil,
         "/dokumen-saya", "training_certificate:#{participant.id}:#{document.id}"}
    end
  end

  defp notify_session_changed(actor, old_session, new_session) do
    changed? =
      old_session.starts_at != new_session.starts_at or
        old_session.ends_at != new_session.ends_at or
        old_session.location != new_session.location

    if changed? do
      participants =
        Repo.all(
          from p in Participant,
            where:
              p.session_id == ^new_session.id and
                p.status in ["terdaftar", "daftar_tunggu"],
            preload: [:employee]
        )

      Enum.each(participants, fn participant ->
        notify_participant_event(actor, participant, new_session, :session_changed,
          supervisor: false
        )
      end)
    end

    :ok
  end

  ## Riwayat & helper

  defp record_history!(participant, action, from_status, actor, opts \\ []) do
    {:ok, _history} =
      %ParticipantHistory{}
      |> ParticipantHistory.changeset(%{
        participant_id: participant.id,
        action: action,
        from_status: from_status,
        to_status: participant.status,
        detail: Keyword.get(opts, :detail),
        reason: Keyword.get(opts, :reason),
        actor_id: actor && actor.id
      })
      |> Repo.insert()

    :ok
  end

  @doc "Tambah bulan ke tanggal dengan penjepit akhir bulan (31 Jan + 1 bulan = 28/29 Feb)."
  def add_months(%Date{} = date, months) when is_integer(months) do
    total = date.year * 12 + (date.month - 1) + months
    year = div(total, 12)
    month = rem(total, 12) + 1
    day = min(date.day, Date.days_in_month(Date.new!(year, month, 1)))
    Date.new!(year, month, day)
  end

  @doc "Format tanggal+jam Jakarta: `21 Des 2026 09.00`."
  def format_datetime(%DateTime{} = utc) do
    jakarta = Attendance.to_jakarta(utc)
    date = Templates.format_date_short(NaiveDateTime.to_date(jakarta))

    "#{date} #{pad(jakarta.hour)}.#{pad(jakarta.minute)}"
  end

  @doc "Label jadwal sesi Jakarta, mis. `21 Des 2026 09.00–15.00 WIB` / lintas hari penuh."
  def session_when_label(%Session{} = session) do
    starts = Attendance.to_jakarta(session.starts_at)
    ends = Attendance.to_jakarta(session.ends_at)

    if NaiveDateTime.to_date(starts) == NaiveDateTime.to_date(ends) do
      "#{format_datetime(session.starts_at)}–#{pad(ends.hour)}.#{pad(ends.minute)} WIB"
    else
      "#{format_datetime(session.starts_at)} – #{format_datetime(session.ends_at)} WIB"
    end
  end

  @doc "Format rupiah: `Rp 1.500.000`; nil tetap nil (biaya kosong bukan nol)."
  def format_rupiah(nil), do: nil

  def format_rupiah(amount) when is_integer(amount) do
    grouped =
      amount
      |> Integer.to_string()
      |> String.reverse()
      |> String.replace(~r/(\d{3})(?=\d)/, "\\1.")
      |> String.reverse()

    "Rp #{grouped}"
  end

  defp pad(number), do: number |> Integer.to_string() |> String.pad_leading(2, "0")

  defp ensure_reason(nil), do: {:error, :reason_required}
  defp ensure_reason(_reason), do: :ok

  defp trim(nil), do: nil

  defp trim(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim(_value), do: nil

  defp stringify_keys(attrs) when is_map(attrs) do
    Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
  end

  defp stringify_keys(_attrs), do: %{}

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(String.trim(id)) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp parse_id(_id), do: nil
end
