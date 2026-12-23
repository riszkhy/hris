defmodule Hris.Safety do
  @moduledoc """
  K3 insiden (FR-19 Sprint 21, disetujui Riszkhy 23 Des 2026
  termasuk default usulan OI-59..OI-66).

  Keputusan yang mengikat:

  - Jenis tetap: insiden cedera/kerusakan, near-miss, kondisi
    tidak aman, tindakan tidak aman. Alur baru -> triase ->
    investigasi -> tindakan_korektif -> verifikasi -> ditutup;
    ditolak/duplikat beralasan, duplikat digabung penanda ke
    laporan utama, tidak dihapus.
  - Pelapor anonim terhadap atasan, tercatat sistem (OI-59):
    identitas pelapor hanya terlihat `k3.manage` + investigator.
    Rate limit 10 laporan/jam/akun. Anti duplikat lunak area+jenis
    2 jam terakhir (peringatan, tetap boleh simpan).
  - Foto maks 5, validasi dokumen FR-11 persis (10 MB, magic
    bytes, IS3 private, diblokir produksi bila storage belum S3).
    Foto/rincian korban/saksi hanya `k3.manage` + investigator;
    akses foto teraudit. Korban kategori kasar saja, tanpa
    diagnosis (OI-63), hari kerja hilang manual HR (OI-64).
  - Keparahan diisi penriase; definisi operasional teks konfigurasi
    HR, bawaan label + contoh. `berat`/`fatal`/`potensial_berat`
    eskalasi netral ke semua `k3.view` + `k3.manage` (OI-61).
    Target triase 1x24 jam, tenggat investigasi 7 hari keparahan
    berat / 14 hari lainnya (OI-62), pengingat bucket Reminders.
  - CAPA berpenanggung jawab + tenggat + bukti; verifikasi oleh
    pihak bukan pelaksana; tutup tanpa CAPA terverifikasi /
    pernyataan tidak perlu tindakan ditolak.
  - Penanda lapor eksternal diisi HR; sistem tidak menyatakan
    tenggat hukum dan tidak mengirim apa pun ke BPJS/Disnaker.
  - Usulan pelatihan ulang menunjuk katalog `keselamatan_k3`,
    tidak otomatis mendaftarkan peserta (OI-32 tetap).
  - Statistik jujur: hari tanpa kecelakaan berlabel berdasarkan
    laporan tercatat; tidak mengurutkan/menilai karyawan.
  - Permission `k3.report`/`k3.view`/`k3.manage` (38 -> 41).
    Satu fungsi otorisasi `access/2` untuk UI, query, foto, export.
  """

  import Ecto.Query, warn: false

  alias Hris.Accounts.User
  alias Hris.Attendance
  alias Hris.Attendance.Storage
  alias Hris.Authorization
  alias Hris.Documents
  alias Hris.Employees.{Department, Employee}
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.RateLimiter
  alias Hris.Repo
  alias Hris.Scheduling.{Shift, ShiftAssignment}
  alias Hris.Training.{Catalog, Participant, Session}

  alias Hris.Safety.{
    Attachment,
    AttachmentAccessLog,
    CorrectiveAction,
    History,
    Investigation,
    Person,
    Report,
    SeverityDefinition,
    TrainingRecommendation,
    Victim
  }

  @max_photos 5
  @open_statuses ~w(baru triase investigasi tindakan_korektif verifikasi)

  def max_photos, do: @max_photos
  def open_statuses, do: @open_statuses

  ## Permission & menu

  def can_report?(actor), do: Authorization.can?(actor, "k3.report")
  def can_manage?(actor), do: Authorization.can?(actor, "k3.manage")

  @doc "k3.view atau k3.manage (manage mengimplikasikan baca ringkas)."
  def can_view?(actor),
    do: Authorization.can?(actor, "k3.view") or Authorization.can?(actor, "k3.manage")

  @doc "Bendera menu layout: Lapor K3 (k3.report), K3 Departemen (punya bawahan)."
  def menu_flags(%User{status: "aktif"} = user) do
    employee = employee_for_user(user)

    atasan =
      employee != nil and
        Repo.exists?(from e in Employee, where: e.supervisor_id == ^employee.id and e.active)

    %{employee: can_report?(user), atasan: atasan}
  end

  def menu_flags(_user), do: %{employee: false, atasan: false}

  @doc "Karyawan terhubung akun user (atau nil)."
  def employee_for_user(%User{id: user_id}) do
    Repo.one(from e in Employee, where: e.user_id == ^user_id, preload: [:department])
  end

  def employee_for_user(_user), do: nil

  ## Otorisasi satu fungsi (matriks privasi §5)

  @doc """
  Matriks akses laporan K3 untuk `actor`:

  - `full` (k3.manage / investigator ditunjuk): rincian korban,
    foto, nama pelapor, saksi, uraian, investigasi.
  - `summary` (k3.view): daftar/statistik tanpa rincian korban,
    pelapor, saksi, foto, uraian bebas.
  - `reporter`: laporan sendiri versi ringkas + uraian sendiri,
    tanpa investigasi/korban.
  - `capa_assignee`: ringkasan + CAPA tugasnya.
  - `supervisor_department`: status + CAPA departemennya, tanpa
    nama pelapor/rincian korban/foto/uraian.
  - selain itu tidak ada akses. Akun nonaktif tidak pernah lolos.
  """
  def access(%User{status: "aktif"} = actor, %Report{} = report) do
    manage = can_manage?(actor)
    investigator = report.investigator_user_id == actor.id
    view = Authorization.can?(actor, "k3.view")
    reporter = report.reporter_user_id == actor.id
    capa = capa_assignee?(actor, report)
    supervisor = supervisor_department?(actor, report)

    %{
      level:
        cond do
          manage -> :manage
          investigator -> :investigator
          view -> :view
          reporter -> :reporter
          capa -> :capa_assignee
          supervisor -> :supervisor_department
          true -> :none
        end,
      manage: manage,
      investigator: investigator,
      full: manage or investigator,
      summary: manage or investigator or view or reporter or capa or supervisor,
      description: manage or investigator or reporter,
      victims: manage or investigator,
      reporter_identity: manage or investigator,
      witnesses: manage or investigator,
      photos: manage or investigator,
      capa: manage or investigator or capa or supervisor,
      reporter: reporter,
      capa_assignee: capa,
      supervisor_department: supervisor
    }
  end

  def access(_actor, _report) do
    %{
      level: :none,
      manage: false,
      investigator: false,
      full: false,
      summary: false,
      description: false,
      victims: false,
      reporter_identity: false,
      witnesses: false,
      photos: false,
      capa: false,
      reporter: false,
      capa_assignee: false,
      supervisor_department: false
    }
  end

  defp capa_assignee?(actor, report) do
    employee_id = employee_id(employee_for_user(actor)) || -1

    Repo.exists?(
      from c in CorrectiveAction,
        where:
          c.report_id == ^report.id and
            (c.assignee_user_id == ^actor.id or c.assignee_employee_id == ^employee_id)
    )
  end

  defp employee_id(nil), do: nil
  defp employee_id(%Employee{id: id}), do: id

  defp supervisor_department?(actor, report) do
    case employee_for_user(actor) do
      nil ->
        false

      employee ->
        dept_match =
          report.department_id != nil and
            Repo.exists?(
              from e in Employee,
                where:
                  e.supervisor_id == ^employee.id and e.active and
                    e.department_id == ^report.department_id
            )

        victim_match =
          Repo.exists?(
            from v in Victim,
              join: e in Employee,
              on: e.id == v.employee_id,
              where: v.report_id == ^report.id and e.supervisor_id == ^employee.id
          )

        dept_match or victim_match
    end
  end

  ## Baca

  @doc "Satu laporan + semua relasi detail, atau nil (ID tidak valid = nil)."
  def get_report(id) do
    case parse_id(id) do
      nil -> nil
      int -> Report |> Repo.get(int) |> preload_report()
    end
  end

  defp preload_report(nil), do: nil

  defp preload_report(report) do
    capas =
      from c in CorrectiveAction,
        order_by: [asc: c.due_on, asc: c.id],
        preload: [:assignee_employee, :assignee_user, :completed_by, :verified_by, :attachments]

    history = from h in History, order_by: [asc: h.inserted_at, asc: h.id], preload: [:actor_user]

    Repo.preload(report, [
      :department,
      :reporter_user,
      :reporter_employee,
      :investigator_user,
      :duplicate_of,
      victims: :employee,
      people: :employee,
      investigation: [],
      corrective_actions: capas,
      attachments: [],
      history: history,
      training_recommendations: [:catalog, :employee, :department]
    ])
  end

  @doc "Daftar laporan untuk k3.view/manage dengan filter layar HR."
  def list_reports(filters \\ %{}) do
    Report
    |> filter_status(filters)
    |> filter_kind(filters)
    |> filter_severity(filters)
    |> filter_department(filters)
    |> filter_dates(filters)
    |> filter_search(filters)
    |> order_by([r], desc: r.occurred_at, desc: r.id)
    |> preload([:department, :investigator_user])
    |> Repo.all()
  end

  defp filter_status(query, filters) do
    case filter_value(filters, :status) do
      status when status in @open_statuses or status in ~w(ditutup ditolak) ->
        where(query, [r], r.status == ^status)

      _ ->
        query
    end
  end

  defp filter_kind(query, filters) do
    case filter_value(filters, :kind) do
      kind
      when kind in ~w(insiden_cedera insiden_kerusakan near_miss kondisi_tidak_aman tindakan_tidak_aman) ->
        where(query, [r], r.kind == ^kind)

      _ ->
        query
    end
  end

  defp filter_severity(query, filters) do
    case filter_value(filters, :severity) do
      severity
      when severity in ~w(ringan sedang berat fatal potensial_ringan potensial_berat) ->
        where(query, [r], r.severity == ^severity)

      _ ->
        query
    end
  end

  defp filter_department(query, filters) do
    case parse_id(filter_value(filters, :department_id)) do
      nil -> query
      id -> where(query, [r], r.department_id == ^id)
    end
  end

  defp filter_dates(query, filters) do
    query
    |> filter_date_from(filter_value(filters, :date_from))
    |> filter_date_to(filter_value(filters, :date_to))
  end

  defp filter_date_from(query, %Date{} = date) do
    from = date |> NaiveDateTime.new!(~T[00:00:00]) |> Attendance.jakarta_to_utc()
    where(query, [r], r.occurred_at >= ^from)
  end

  defp filter_date_from(query, value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> filter_date_from(query, date)
      _ -> query
    end
  end

  defp filter_date_from(query, _value), do: query

  defp filter_date_to(query, %Date{} = date) do
    to = date |> Date.add(1) |> NaiveDateTime.new!(~T[00:00:00]) |> Attendance.jakarta_to_utc()
    where(query, [r], r.occurred_at < ^to)
  end

  defp filter_date_to(query, value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> filter_date_to(query, date)
      _ -> query
    end
  end

  defp filter_date_to(query, _value), do: query

  # Cari hanya area + ID: uraian bebas tidak dicari/ditampilkan ke
  # k3.view (bisa memuat rincian korban).
  defp filter_search(query, filters) do
    case filter_value(filters, :search) do
      search when is_binary(search) and search != "" ->
        pattern = "%" <> String.trim(search) <> "%"
        where(query, [r], ilike(r.area, ^pattern))

      _ ->
        query
    end
  end

  defp filter_value(filters, key),
    do: Map.get(filters, key) || Map.get(filters, to_string(key))

  @doc "Laporan Saya: hanya laporan aktor sendiri, versi ringkas."
  def list_my_reports(%User{} = actor) do
    Repo.all(
      from r in Report,
        where: r.reporter_user_id == ^actor.id,
        order_by: [desc: r.inserted_at, desc: r.id],
        preload: [:department]
    )
  end

  def list_my_reports(_actor), do: []

  @doc """
  Ringkasan departemen atasan: laporan departemen bawahan langsung
  + laporan korban bawahannya, dengan CAPA. Tanpa pelapor/korban
  di query tampilan (preload hanya departemen + CAPA).
  """
  def list_department_reports(%User{} = actor) do
    case employee_for_user(actor) do
      nil ->
        []

      employee ->
        department_ids =
          Repo.all(
            from e in Employee,
              where: e.supervisor_id == ^employee.id and e.active and not is_nil(e.department_id),
              select: e.department_id,
              distinct: true
          )

        victim_report_ids =
          Repo.all(
            from v in Victim,
              join: e in Employee,
              on: e.id == v.employee_id,
              where: e.supervisor_id == ^employee.id,
              select: v.report_id,
              distinct: true
          )

        capas =
          from c in CorrectiveAction,
            order_by: [asc: c.due_on, asc: c.id],
            preload: [:assignee_employee]

        Repo.all(
          from r in Report,
            where: r.department_id in ^department_ids or r.id in ^victim_report_ids,
            order_by: [desc: r.occurred_at, desc: r.id],
            preload: [:department, corrective_actions: ^capas]
        )
    end
  end

  def list_department_reports(_actor), do: []

  @doc "CAPA yang ditugaskan ke aktor (akun/karyawan terhubung), belum terverifikasi."
  def list_my_capas(%User{} = actor) do
    employee_id = employee_id(employee_for_user(actor)) || -1

    Repo.all(
      from c in CorrectiveAction,
        where:
          c.status in ["terbuka", "selesai_menunggu_verifikasi"] and
            (c.assignee_user_id == ^actor.id or c.assignee_employee_id == ^employee_id),
        order_by: [asc: c.due_on, asc: c.id],
        preload: [report: :department]
    )
  end

  def list_my_capas(_actor), do: []

  @doc """
  Anti duplikat lunak: laporan area + jenis sama 2 jam terakhir.
  Hanya ringkasan id/jenis/area/waktu — tanpa pelapor/uraian.
  """
  def possible_duplicates(attrs, now \\ Attendance.utc_now()) do
    attrs = stringify_keys(attrs)
    kind = attrs["kind"]
    area = attrs["area"] |> to_string() |> String.trim()
    since = DateTime.add(now, -2 * 3_600, :second)

    if kind in Report.kinds() and area != "" do
      Repo.all(
        from r in Report,
          where:
            r.kind == ^kind and r.inserted_at >= ^since and r.status != "ditolak" and
              ilike(r.area, ^area),
          order_by: [desc: r.inserted_at],
          select: %{id: r.id, kind: r.kind, area: r.area, inserted_at: r.inserted_at}
      )
    else
      []
    end
  end

  ## Lapor dari HP

  @doc """
  Buat laporan K3. `files`: daftar `%{binary, content_type,
  filename}` maks #{@max_photos} foto (validasi FR-11 persis).
  Mengembalikan `{:ok, report}` atau `{:error, alasan}`:
  `:unauthorized | :rate_limited | :too_many_photos |
  :storage_not_configured | :occurred_in_future | changeset |
  {:storage_failed, _}`.
  """
  def create_report(actor, attrs, files \\ []) do
    with :ok <- ensure_report(actor),
         {:ok, normalized} <- normalize_report_attrs(actor, attrs),
         {:ok, validated} <- validate_files(files),
         changeset = Report.changeset(%Report{}, normalized),
         :ok <- ensure_valid(changeset),
         :ok <- ensure_rate_limit(actor) do
      reporter_employee = employee_for_user(actor)

      report = %Report{
        reporter_user_id: actor.id,
        reporter_employee_id: employee_id(reporter_employee),
        shift_name: shift_snapshot(reporter_employee, normalized["occurred_at"]),
        status: "baru"
      }

      changeset = Report.changeset(report, normalized)
      store_files(validated, fn keys -> insert_report(actor, changeset, validated, keys) end)
    end
  end

  defp insert_report(actor, changeset, validated, keys) do
    Notifications.transact(fn ->
      with {:ok, report} <- Repo.insert(changeset),
           :ok <- insert_attachments(actor, report, validated, keys, "laporan", nil),
           {:ok, _} <- insert_history(report, actor, "dilaporkan", nil, "baru", nil, nil) do
        # Kabar langsung ke k3.manage (OI-60), pelaku dilewati,
        # isi netral tanpa pelapor/korban/foto.
        Events.notify_permission_holders(
          "k3.manage",
          %{
            event_type: "k3_report_created",
            category: "k3",
            title: "Laporan K3 baru",
            body:
              neutral_body(
                report,
                "Laporan #{Report.kind_label(report.kind)} baru masuk dan belum ditriase."
              ),
            email_body:
              neutral_body(
                report,
                "Laporan #{Report.kind_label(report.kind)} baru masuk dan belum ditriase."
              ),
            path: "/hr/k3/#{report.id}",
            entity_type: "k3_report",
            entity_id: report.id,
            dedupe_key: "k3_report_created:#{report.id}"
          },
          exclude_user_ids: [actor.id]
        )

        {:ok, preload_report(report)}
      end
    end)
  end

  defp normalize_report_attrs(actor, attrs) do
    attrs = stringify_keys(attrs)
    reporter_employee = employee_for_user(actor)

    department_id =
      parse_id(attrs["department_id"]) ||
        (reporter_employee && reporter_employee.department_id)

    with {:ok, occurred_at} <- parse_occurred_at(attrs["occurred_at"]),
         :ok <- ensure_not_future(occurred_at) do
      {:ok,
       %{
         "kind" => attrs["kind"],
         "occurred_at" => occurred_at,
         "area" => trim_or_nil(attrs["area"]),
         "department_id" => department_id,
         "description" => trim_or_nil(attrs["description"]),
         "has_victim" => truthy?(attrs["has_victim"]),
         # Nama pelapor lapangan hanya dari penginput k3.manage
         # (atasan/HR melaporkan atas nama kejadian).
         "field_reporter_name" =>
           if(can_manage?(actor), do: trim_or_nil(attrs["field_reporter_name"]))
       }}
    end
  end

  defp parse_occurred_at(nil), do: {:ok, Attendance.utc_now()}
  defp parse_occurred_at(""), do: {:ok, Attendance.utc_now()}
  defp parse_occurred_at(%DateTime{} = datetime), do: {:ok, DateTime.truncate(datetime, :second)}

  defp parse_occurred_at(%NaiveDateTime{} = naive),
    do: {:ok, Attendance.jakarta_to_utc(NaiveDateTime.truncate(naive, :second))}

  defp parse_occurred_at(value) when is_binary(value) do
    value = String.trim(value)

    cond do
      match?({:ok, _, _}, DateTime.from_iso8601(value)) ->
        {:ok, datetime, _offset} = DateTime.from_iso8601(value)
        {:ok, DateTime.truncate(datetime, :second)}

      true ->
        naive =
          case NaiveDateTime.from_iso8601(value) do
            {:ok, naive} -> {:ok, naive}
            _ -> NaiveDateTime.from_iso8601(value <> ":00")
          end

        case naive do
          {:ok, naive} -> {:ok, Attendance.jakarta_to_utc(NaiveDateTime.truncate(naive, :second))}
          _ -> {:error, :invalid_occurred_at}
        end
    end
  end

  defp parse_occurred_at(_value), do: {:error, :invalid_occurred_at}

  defp ensure_not_future(occurred_at) do
    if DateTime.compare(occurred_at, DateTime.add(Attendance.utc_now(), 300, :second)) == :gt do
      {:error, :occurred_in_future}
    else
      :ok
    end
  end

  @doc "Selisih jam laporan terlambat (kejadian -> lapor), untuk penanda layar."
  def late_hours(%Report{occurred_at: occurred_at, inserted_at: inserted_at}) do
    max(div(DateTime.diff(inserted_at, occurred_at, :second), 3_600), 0)
  end

  defp shift_snapshot(nil, _occurred_at), do: nil

  defp shift_snapshot(%Employee{} = employee, occurred_at) do
    date = occurred_at |> Attendance.to_jakarta() |> NaiveDateTime.to_date()

    Repo.one(
      from a in ShiftAssignment,
        join: s in Shift,
        on: s.id == a.shift_id,
        where:
          a.employee_id == ^employee.id and a.effective_from <= ^date and
            (is_nil(a.effective_until) or a.effective_until >= ^date),
        order_by: [desc: a.effective_from, desc: a.id],
        limit: 1,
        select: s.name
    )
  end

  defp ensure_report(actor) do
    if can_report?(actor), do: :ok, else: {:error, :unauthorized}
  end

  defp ensure_rate_limit(actor) do
    case RateLimiter.check_and_record_k3_report(actor.id) do
      :ok -> :ok
      {:error, _retry} -> {:error, :rate_limited}
    end
  end

  ## Lampiran (jalur FR-11)

  defp validate_files(files) when is_list(files) do
    cond do
      length(files) > @max_photos ->
        {:error, :too_many_photos}

      files != [] and Documents.storage_blocked?() ->
        {:error, :storage_not_configured}

      true ->
        Enum.reduce_while(files, {:ok, []}, fn file, {:ok, acc} ->
          case Documents.validate_file(file) do
            {:ok, validated} -> {:cont, {:ok, acc ++ [validated]}}
            {:error, reason} -> {:halt, {:error, reason}}
          end
        end)
    end
  end

  defp validate_files(_files), do: {:error, :document_file_required}

  # Simpan berkas dulu, lalu metadata dalam transaksi pemanggil;
  # gagal apa pun membersihkan berkas yatim (pola dokumen FR-11).
  defp store_files([], insert_fun), do: insert_fun.([])

  defp store_files(validated, insert_fun) do
    keys =
      Enum.map(validated, fn file ->
        ext = file.content_type |> String.split("/") |> List.last()
        unique = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
        "k3-attachments/#{unique}.#{ext}"
      end)

    stored =
      Enum.zip(keys, validated)
      |> Enum.reduce_while(:ok, fn {key, file}, :ok ->
        case Storage.put(key, file.binary, file.content_type) do
          :ok -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)

    case stored do
      :ok ->
        try do
          case insert_fun.(keys) do
            {:ok, _} = ok ->
              ok

            {:error, _} = error ->
              Enum.each(keys, &Storage.delete/1)
              error
          end
        rescue
          error ->
            Enum.each(keys, &Storage.delete/1)
            reraise error, __STACKTRACE__
        end

      {:error, reason} ->
        Enum.each(keys, &Storage.delete/1)
        {:error, {:storage_failed, reason}}
    end
  end

  defp insert_attachments(_actor, _report, [], [], _context, _capa_id), do: :ok

  defp insert_attachments(actor, report, validated, keys, context, capa_id) do
    Enum.zip(validated, keys)
    |> Enum.reduce_while(:ok, fn {file, key}, :ok ->
      attachment = %Attachment{
        report_id: report.id,
        corrective_action_id: capa_id,
        context: context,
        storage_key: key,
        content_type: file.content_type,
        byte_size: byte_size(file.binary),
        original_filename: file.filename,
        uploaded_by_id: actor.id
      }

      case Repo.insert(attachment) do
        {:ok, inserted} ->
          case record_attachment_access(actor, inserted, "upload") do
            {:ok, _} -> {:cont, :ok}
            {:error, changeset} -> {:halt, {:error, changeset}}
          end

        {:error, changeset} ->
          {:halt, {:error, changeset}}
      end
    end)
  end

  @doc "Lampiran per id atau nil."
  def get_attachment(id) do
    case parse_id(id) do
      nil -> nil
      int -> Attachment |> Repo.get(int) |> preload_attachment()
    end
  end

  defp preload_attachment(nil), do: nil
  defp preload_attachment(attachment), do: Repo.preload(attachment, [:report])

  @doc "Foto hanya k3.manage + investigator (matriks §5)."
  def can_view_attachment?(actor, %Attachment{report: %Report{} = report}),
    do: access(actor, report).photos

  def can_view_attachment?(actor, %Attachment{report_id: report_id}) do
    case Repo.get(Report, report_id) do
      nil -> false
      report -> access(actor, report).photos
    end
  end

  def can_view_attachment?(_actor, _attachment), do: false

  @doc "Audit akses lampiran; controller memanggil sebelum byte dikirim."
  def record_attachment_access(actor, %Attachment{} = attachment, action) do
    %AttachmentAccessLog{}
    |> AttachmentAccessLog.changeset(%{
      attachment_id: attachment.id,
      report_id: attachment.report_id,
      actor_id: actor && actor.id,
      action: action
    })
    |> Repo.insert()
  end

  @doc "Tambah lampiran investigasi/laporan (k3.manage/investigator)."
  def add_attachment(actor, %Report{} = report, file, context \\ "investigasi") do
    report = fresh_report(report)

    with :ok <- ensure_full(actor, report),
         :ok <- ensure_context(context),
         {:ok, validated} <- validate_files([file]) do
      store_files(validated, fn keys ->
        Notifications.transact(fn ->
          with :ok <- insert_attachments(actor, report, validated, keys, context, nil),
               {:ok, _} <-
                 insert_history(
                   report,
                   actor,
                   "lampiran_ditambah",
                   report.status,
                   report.status,
                   nil,
                   context
                 ) do
            {:ok, preload_report(report)}
          end
        end)
      end)
    end
  end

  defp ensure_context(context) when context in ~w(laporan investigasi), do: :ok
  defp ensure_context(_context), do: {:error, :invalid_context}

  ## Triase / tolak / duplikat

  @doc """
  Triase (k3.manage): jenis final (berubah wajib beralasan
  tercatat), keparahan, investigator, penanda lapor eksternal,
  tenggat investigasi 7/14 hari. Keparahan berat memicu eskalasi
  netral ke k3.view + k3.manage; pelapor dikabari ringkas.
  """
  def triage(actor, %Report{} = report, attrs) do
    report = fresh_report(report)
    attrs = stringify_keys(attrs)
    kind = attrs["kind"] || report.kind
    severity = attrs["severity"]
    reason = trim_or_nil(attrs["classification_change_reason"])
    external = attrs["external_report_status"] || report.external_report_status

    with :ok <- ensure_manage(actor),
         :ok <- ensure_status(report, ~w(baru triase)),
         :ok <- ensure_kind(kind),
         :ok <- ensure_severity(kind, severity),
         :ok <- ensure_classification_reason(report, kind, reason),
         {:ok, investigator_id} <- parse_optional_user(attrs["investigator_user_id"]),
         :ok <- ensure_external(external) do
      now = Attendance.utc_now()
      today = Attendance.jakarta_today(now)

      escalate? =
        Report.escalation_severity?(severity) and not Report.escalation_severity?(report.severity)

      changes = %{
        kind: kind,
        severity: severity,
        status: "triase",
        triaged_at: report.triaged_at || now,
        triaged_by_id: report.triaged_by_id || actor.id,
        investigator_user_id: investigator_id || report.investigator_user_id,
        investigation_due_on:
          report.investigation_due_on ||
            Date.add(today, if(Report.escalation_severity?(severity), do: 7, else: 14)),
        external_report_status: external,
        external_flagged_at: external_flagged_at(report, external, now),
        external_reported_on: external_reported_on(report, external, attrs, today),
        external_note: trim_or_nil(attrs["external_note"]) || report.external_note
      }

      changes =
        if kind != report.kind do
          Map.merge(changes, %{
            classification_changed_from: report.kind,
            classification_changed_by_id: actor.id,
            classification_change_reason: reason
          })
        else
          changes
        end

      Notifications.transact(fn ->
        with {:ok, updated} <- update_report(report, changes),
             {:ok, _} <-
               insert_history(updated, actor, "triase", report.status, "triase", reason, severity) do
          notify_reporter(updated, actor, %{
            event_type: "k3_report_triaged",
            title: "Laporan K3 Anda ditriase",
            body: "Laporan K3 Anda sudah ditriase dan ditindaklanjuti tim K3/HR.",
            dedupe_key: "k3_report_triaged:#{updated.id}:#{DateTime.to_unix(now)}"
          })

          if escalate? do
            body =
              neutral_body(
                updated,
                "Eskalasi K3: laporan #{Report.kind_label(updated.kind)} keparahan " <>
                  "#{Report.severity_label(updated.severity)} perlu perhatian segera."
              )

            for permission <- ["k3.view", "k3.manage"] do
              Events.notify_permission_holders(
                permission,
                %{
                  event_type: "k3_escalation",
                  category: "k3",
                  title: "Eskalasi K3 keparahan tinggi",
                  body: body,
                  email_body: body,
                  path: "/hr/k3/#{updated.id}",
                  entity_type: "k3_report",
                  entity_id: updated.id,
                  dedupe_key: "k3_escalation:#{updated.id}:#{severity}"
                },
                exclude_user_ids: [actor.id]
              )
            end
          end

          {:ok, preload_report(updated)}
        end
      end)
    end
  end

  @doc """
  Tolak laporan (k3.manage, beralasan): bukan K3 atau duplikat
  digabung penanda ke laporan utama (`duplicate_of_id`), laporan
  tidak dihapus. Pelapor dikabari ringkas.
  """
  def reject_report(actor, %Report{} = report, attrs) do
    report = fresh_report(report)
    attrs = stringify_keys(attrs)
    reason = trim_or_nil(attrs["reason"] || attrs["rejection_reason"])
    duplicate_of_id = parse_id(attrs["duplicate_of_id"])

    with :ok <- ensure_manage(actor),
         :ok <- ensure_status(report, ~w(baru triase)),
         :ok <- ensure_reason(reason),
         :ok <- ensure_duplicate_target(report, duplicate_of_id) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_report(report, %{
                 status: "ditolak",
                 rejection_reason: reason,
                 duplicate_of_id: duplicate_of_id
               }),
             {:ok, _} <-
               insert_history(updated, actor, "ditolak", report.status, "ditolak", reason, nil) do
          notify_reporter(updated, actor, %{
            event_type: "k3_report_rejected",
            title: "Laporan K3 Anda selesai ditinjau",
            body: "Laporan K3 Anda sudah ditinjau tim K3/HR. Terima kasih sudah melapor.",
            dedupe_key: "k3_report_rejected:#{updated.id}"
          })

          {:ok, preload_report(updated)}
        end
      end)
    end
  end

  defp ensure_duplicate_target(_report, nil), do: :ok

  defp ensure_duplicate_target(report, duplicate_of_id) do
    cond do
      duplicate_of_id == report.id ->
        {:error, :duplicate_self}

      true ->
        case Repo.get(Report, duplicate_of_id) do
          %Report{status: "ditolak"} -> {:error, :duplicate_target_rejected}
          %Report{} -> :ok
          nil -> {:error, :duplicate_not_found}
        end
    end
  end

  @doc "Perbarui penanda pelaporan eksternal (k3.manage; tanpa tenggat hukum karangan)."
  def update_external_report(actor, %Report{} = report, attrs) do
    report = fresh_report(report)
    attrs = stringify_keys(attrs)
    external = attrs["external_report_status"]
    today = Attendance.jakarta_today()

    with :ok <- ensure_manage(actor),
         :ok <- ensure_status(report, @open_statuses ++ ["ditutup"]),
         :ok <- ensure_external(external) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_report(report, %{
                 external_report_status: external,
                 external_flagged_at: external_flagged_at(report, external, Attendance.utc_now()),
                 external_reported_on: external_reported_on(report, external, attrs, today),
                 external_note: trim_or_nil(attrs["external_note"])
               }),
             {:ok, _} <-
               insert_history(
                 updated,
                 actor,
                 "lapor_eksternal",
                 report.status,
                 report.status,
                 nil,
                 external
               ) do
          {:ok, preload_report(updated)}
        end
      end)
    end
  end

  defp external_flagged_at(report, "perlu_belum", now),
    do: report.external_flagged_at || now

  defp external_flagged_at(_report, _external, _now), do: nil

  defp external_reported_on(report, "sudah", attrs, today) do
    parse_date(attrs["external_reported_on"]) || report.external_reported_on || today
  end

  defp external_reported_on(_report, _external, _attrs, _today), do: nil

  ## Investigasi

  @doc "Mulai investigasi dari triase (k3.manage/investigator)."
  def start_investigation(actor, %Report{} = report) do
    report = fresh_report(report)

    with :ok <- ensure_manage_or_investigator(actor, report),
         :ok <- ensure_status(report, ["triase"]) do
      Notifications.transact(fn ->
        investigator_id = report.investigator_user_id || actor.id

        with {:ok, updated} <-
               update_report(report, %{
                 status: "investigasi",
                 investigator_user_id: investigator_id
               }),
             {:ok, _investigation} <- ensure_investigation(updated, investigator_id),
             {:ok, _} <-
               insert_history(
                 updated,
                 actor,
                 "investigasi_dimulai",
                 "triase",
                 "investigasi",
                 nil,
                 nil
               ) do
          {:ok, preload_report(updated)}
        end
      end)
    end
  end

  @doc """
  Jalur cepat triase -> tindakan korektif untuk ringan/kondisi
  (k3.manage, beralasan). Cedera sedang ke atas dan potensial
  berat wajib investigasi, jalur cepat ditolak.
  """
  def fast_track(actor, %Report{} = report, reason) do
    report = fresh_report(report)
    reason = trim_or_nil(reason)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_status(report, ["triase"]),
         :ok <- ensure_reason(reason),
         :ok <- ensure_fast_track_allowed(report) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_report(report, %{status: "tindakan_korektif", fast_track_reason: reason}),
             {:ok, _} <-
               insert_history(
                 updated,
                 actor,
                 "jalur_cepat",
                 "triase",
                 "tindakan_korektif",
                 reason,
                 nil
               ) do
          {:ok, preload_report(updated)}
        end
      end)
    end
  end

  defp ensure_fast_track_allowed(report) do
    if Report.investigation_required?(report),
      do: {:error, :investigation_required},
      else: :ok
  end

  @doc """
  Simpan investigasi (k3.manage/investigator). `complete: true`
  menuntut kronologi + akar masalah + utama + kesimpulan, lalu
  laporan masuk tindakan korektif.
  """
  def save_investigation(actor, %Report{} = report, attrs, opts \\ []) do
    report = fresh_report(report)
    complete? = Keyword.get(opts, :complete, false)
    attrs = normalize_investigation_attrs(attrs)

    with :ok <- ensure_manage_or_investigator(actor, report),
         :ok <- ensure_status(report, ~w(investigasi tindakan_korektif)) do
      investigation =
        Repo.get_by(Investigation, report_id: report.id) ||
          %Investigation{
            report_id: report.id,
            investigator_user_id: report.investigator_user_id || actor.id
          }

      changeset = Investigation.changeset(investigation, attrs)

      changeset =
        if complete?, do: validate_investigation_complete(changeset), else: changeset

      if changeset.valid? do
        Notifications.transact(fn ->
          changeset =
            if complete? do
              Ecto.Changeset.put_change(changeset, :completed_at, Attendance.utc_now())
            else
              changeset
            end

          with {:ok, _saved} <- Repo.insert_or_update(changeset),
               {:ok, updated} <- maybe_complete_investigation(report, complete?),
               {:ok, _} <-
                 insert_history(
                   updated,
                   actor,
                   if(complete?, do: "investigasi_selesai", else: "investigasi_disimpan"),
                   report.status,
                   updated.status,
                   nil,
                   nil
                 ) do
            {:ok, preload_report(updated)}
          end
        end)
      else
        {:error, %{changeset | action: :insert}}
      end
    end
  end

  defp maybe_complete_investigation(report, false), do: {:ok, report}

  defp maybe_complete_investigation(%Report{status: "investigasi"} = report, true),
    do: update_report(report, %{status: "tindakan_korektif"})

  defp maybe_complete_investigation(report, true), do: {:ok, report}

  defp validate_investigation_complete(changeset) do
    changeset
    |> Ecto.Changeset.validate_required([:chronology, :conclusion, :primary_root_cause],
      message: "wajib diisi untuk menyelesaikan investigasi"
    )
    |> validate_root_causes_present()
  end

  defp validate_root_causes_present(changeset) do
    case Ecto.Changeset.get_field(changeset, :root_causes) do
      causes when is_list(causes) and causes != [] -> changeset
      _ -> Ecto.Changeset.add_error(changeset, :root_causes, "pilih minimal satu akar masalah")
    end
  end

  defp normalize_investigation_attrs(attrs) do
    attrs = stringify_keys(attrs)

    root_causes =
      case attrs["root_causes"] do
        causes when is_list(causes) -> Enum.filter(causes, &(&1 in Investigation.root_causes()))
        cause when is_binary(cause) and cause != "" -> [cause]
        _ -> []
      end

    %{
      "chronology" => trim_or_nil(attrs["chronology"]),
      "root_causes" => root_causes,
      "primary_root_cause" => trim_or_nil(attrs["primary_root_cause"]),
      "contributing_factors" => trim_or_nil(attrs["contributing_factors"]),
      "conclusion" => trim_or_nil(attrs["conclusion"]),
      "needs_retraining" => truthy?(attrs["needs_retraining"])
    }
  end

  defp ensure_investigation(report, investigator_id) do
    case Repo.get_by(Investigation, report_id: report.id) do
      nil ->
        %Investigation{report_id: report.id, investigator_user_id: investigator_id}
        |> Repo.insert()

      investigation ->
        {:ok, investigation}
    end
  end

  ## Korban & pihak terlibat (privasi sempit)

  @doc "Tambah korban kategori kasar (k3.manage/investigator). Tanpa diagnosis."
  def add_victim(actor, %Report{} = report, attrs) do
    report = fresh_report(report)

    with :ok <- ensure_full(actor, report),
         :ok <- ensure_status(report, @open_statuses) do
      changeset =
        %Victim{report_id: report.id}
        |> Victim.changeset(normalize_victim_attrs(attrs))

      Notifications.transact(fn ->
        with {:ok, _victim} <- Repo.insert(changeset),
             {:ok, updated} <- update_report(report, %{has_victim: true}),
             {:ok, _} <-
               insert_history(
                 updated,
                 actor,
                 "korban_dicatat",
                 report.status,
                 report.status,
                 nil,
                 nil
               ) do
          {:ok, preload_report(updated)}
        end
      end)
    end
  end

  @doc "Perbarui korban (hari kerja hilang manual HR, status kembali bekerja)."
  def update_victim(actor, %Victim{} = victim, attrs) do
    victim = Repo.get!(Victim, victim.id)
    report = Repo.get!(Report, victim.report_id)

    with :ok <- ensure_full(actor, report) do
      changeset = Victim.changeset(victim, normalize_victim_attrs(attrs))

      Notifications.transact(fn ->
        with {:ok, _victim} <- Repo.update(changeset),
             {:ok, _} <-
               insert_history(
                 report,
                 actor,
                 "korban_diperbarui",
                 report.status,
                 report.status,
                 nil,
                 nil
               ) do
          {:ok, preload_report(report)}
        end
      end)
    end
  end

  @doc "Hapus baris korban salah catat (k3.manage saja)."
  def remove_victim(actor, %Victim{} = victim) do
    victim = Repo.get!(Victim, victim.id)
    report = Repo.get!(Report, victim.report_id)

    with :ok <- ensure_manage(actor) do
      Notifications.transact(fn ->
        with {:ok, _} <- Repo.delete(victim),
             {:ok, _} <-
               insert_history(
                 report,
                 actor,
                 "korban_dihapus",
                 report.status,
                 report.status,
                 nil,
                 nil
               ) do
          {:ok, preload_report(report)}
        end
      end)
    end
  end

  defp normalize_victim_attrs(attrs) do
    attrs = stringify_keys(attrs)

    %{
      "employee_id" => parse_id(attrs["employee_id"]),
      "external_name" => trim_or_nil(attrs["external_name"]),
      "external_note" => trim_or_nil(attrs["external_note"]),
      "body_part" => trim_or_nil(attrs["body_part"]),
      "first_action" => trim_or_nil(attrs["first_action"]),
      "lost_workdays" => parse_integer(attrs["lost_workdays"]),
      "return_status" => trim_or_nil(attrs["return_status"]) || "belum_kembali"
    }
  end

  @doc "Tambah saksi/terlibat/penolong (k3.manage/investigator)."
  def add_person(actor, %Report{} = report, attrs) do
    report = fresh_report(report)
    attrs = stringify_keys(attrs)

    with :ok <- ensure_full(actor, report),
         :ok <- ensure_status(report, @open_statuses) do
      changeset =
        %Person{report_id: report.id}
        |> Person.changeset(%{
          "employee_id" => parse_id(attrs["employee_id"]),
          "name" => trim_or_nil(attrs["name"]),
          "role" => attrs["role"]
        })

      Notifications.transact(fn ->
        with {:ok, _person} <- Repo.insert(changeset),
             {:ok, _} <-
               insert_history(
                 report,
                 actor,
                 "pihak_dicatat",
                 report.status,
                 report.status,
                 nil,
                 attrs["role"]
               ) do
          {:ok, preload_report(report)}
        end
      end)
    end
  end

  @doc "Hapus pihak terlibat salah catat (k3.manage saja)."
  def remove_person(actor, %Person{} = person) do
    person = Repo.get!(Person, person.id)
    report = Repo.get!(Report, person.report_id)

    with :ok <- ensure_manage(actor) do
      Notifications.transact(fn ->
        with {:ok, _} <- Repo.delete(person),
             {:ok, _} <-
               insert_history(
                 report,
                 actor,
                 "pihak_dihapus",
                 report.status,
                 report.status,
                 nil,
                 nil
               ) do
          {:ok, preload_report(report)}
        end
      end)
    end
  end

  ## CAPA

  @doc """
  Tambah CAPA (k3.manage/investigator): uraian, jenis korektif/
  preventif, penanggung jawab karyawan/akun/label, tenggat.
  Penanggung jawab berakun dikabari saat ditunjuk.
  """
  def add_capa(actor, %Report{} = report, attrs) do
    report = fresh_report(report)
    attrs = stringify_keys(attrs)
    assignee_employee_id = parse_id(attrs["assignee_employee_id"])

    assignee_user_id =
      parse_id(attrs["assignee_user_id"]) || user_id_for_employee(assignee_employee_id)

    with :ok <- ensure_manage_or_investigator(actor, report),
         :ok <- ensure_status(report, ~w(investigasi tindakan_korektif verifikasi)) do
      changeset =
        %CorrectiveAction{report_id: report.id}
        |> CorrectiveAction.changeset(%{
          "description" => trim_or_nil(attrs["description"]),
          "kind" => attrs["kind"] || "korektif",
          "assignee_user_id" => assignee_user_id,
          "assignee_employee_id" => assignee_employee_id,
          "assignee_label" => trim_or_nil(attrs["assignee_label"]),
          "due_on" => parse_date(attrs["due_on"]) || attrs["due_on"]
        })

      Notifications.transact(fn ->
        with {:ok, capa} <- Repo.insert(changeset),
             {:ok, updated} <- maybe_reopen_for_capa(report),
             {:ok, _} <-
               insert_history(
                 updated,
                 actor,
                 "capa_ditambah",
                 report.status,
                 updated.status,
                 nil,
                 capa.description
               ) do
          notify_capa_assignee(capa, actor, %{
            event_type: "k3_capa_assigned",
            title: "Tindakan korektif K3 ditugaskan",
            body:
              "Anda ditunjuk penanggung jawab tindakan korektif K3 tenggat " <>
                "#{format_date(capa.due_on)}. Buka menu Lapor K3 untuk rincian tugas Anda.",
            dedupe_key: "k3_capa_assigned:#{capa.id}"
          })

          {:ok, preload_report(updated)}
        end
      end)
    end
  end

  defp maybe_reopen_for_capa(%Report{status: "verifikasi"} = report),
    do: update_report(report, %{status: "tindakan_korektif"})

  defp maybe_reopen_for_capa(report), do: {:ok, report}

  @doc """
  Pelaksana menandai CAPA selesai + bukti catatan dan/atau foto
  maks #{@max_photos} (validasi FR-11). Semua CAPA selesai ->
  laporan masuk verifikasi.
  """
  def complete_capa(actor, %CorrectiveAction{} = capa, evidence_note, files \\ []) do
    capa = Repo.get!(CorrectiveAction, capa.id)
    report = Repo.get!(Report, capa.report_id)
    evidence_note = trim_or_nil(evidence_note)

    with :ok <- ensure_capa_executor(actor, capa),
         :ok <- ensure_capa_status(capa, ["terbuka"]),
         :ok <- ensure_evidence(evidence_note, files),
         {:ok, validated} <- validate_files(files) do
      store_files(validated, fn keys ->
        Notifications.transact(fn ->
          with {:ok, updated_capa} <-
                 capa
                 |> Ecto.Changeset.change(%{
                   status: "selesai_menunggu_verifikasi",
                   evidence_note: evidence_note,
                   completed_at: Attendance.utc_now(),
                   completed_by_id: actor.id,
                   verification_rejection_reason: nil
                 })
                 |> Repo.update(),
               :ok <- insert_attachments(actor, report, validated, keys, "capa", capa.id),
               {:ok, updated} <- recompute_report_status(report),
               {:ok, _} <-
                 insert_history(
                   updated,
                   actor,
                   "capa_selesai",
                   report.status,
                   updated.status,
                   nil,
                   updated_capa.description
                 ) do
            {:ok, preload_report(updated)}
          end
        end)
      end)
    end
  end

  @doc """
  Verifikasi CAPA (k3.manage/investigator, BUKAN pelaksana):
  terima -> terverifikasi; tolak beralasan -> CAPA terbuka lagi
  dan penanggung jawab dikabari.
  """
  def verify_capa(actor, %CorrectiveAction{} = capa, decision, reason \\ nil) do
    capa = Repo.get!(CorrectiveAction, capa.id)
    report = Repo.get!(Report, capa.report_id)
    reason = trim_or_nil(reason)

    with :ok <- ensure_capa_status(capa, ["selesai_menunggu_verifikasi"]),
         :ok <- ensure_not_executor(actor, capa),
         :ok <- ensure_manage_or_investigator(actor, report),
         :ok <- ensure_decision(decision, reason) do
      changes =
        if decision == "terima" do
          %{
            status: "terverifikasi",
            verified_at: Attendance.utc_now(),
            verified_by_id: actor.id,
            verification_rejection_reason: nil
          }
        else
          %{
            status: "terbuka",
            verified_at: nil,
            verified_by_id: nil,
            verification_rejection_reason: reason,
            completed_at: nil,
            completed_by_id: nil
          }
        end

      Notifications.transact(fn ->
        with {:ok, updated_capa} <- capa |> Ecto.Changeset.change(changes) |> Repo.update(),
             {:ok, updated} <- recompute_report_status(report),
             {:ok, _} <-
               insert_history(
                 updated,
                 actor,
                 if(decision == "terima",
                   do: "capa_terverifikasi",
                   else: "capa_verifikasi_ditolak"
                 ),
                 report.status,
                 updated.status,
                 reason,
                 updated_capa.description
               ) do
          if decision != "terima" do
            notify_capa_assignee(updated_capa, actor, %{
              event_type: "k3_capa_verification_rejected",
              title: "Verifikasi tindakan korektif K3 ditolak",
              body:
                "Bukti tindakan korektif K3 Anda belum diterima verifikator. " <>
                  "Buka menu Lapor K3 untuk menindaklanjuti.",
              dedupe_key:
                "k3_capa_verification_rejected:#{capa.id}:#{DateTime.to_unix(Attendance.utc_now())}"
            })
          end

          {:ok, preload_report(updated)}
        end
      end)
    end
  end

  @doc "Batalkan CAPA yang tidak bisa dilakukan (k3.manage, beralasan)."
  def cancel_capa(actor, %CorrectiveAction{} = capa, reason) do
    capa = Repo.get!(CorrectiveAction, capa.id)
    report = Repo.get!(Report, capa.report_id)
    reason = trim_or_nil(reason)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_capa_status(capa, ~w(terbuka selesai_menunggu_verifikasi)),
         :ok <- ensure_reason(reason) do
      Notifications.transact(fn ->
        with {:ok, updated_capa} <-
               capa
               |> Ecto.Changeset.change(%{
                 status: "dibatalkan",
                 cancelled_at: Attendance.utc_now(),
                 cancelled_by_id: actor.id,
                 cancellation_reason: reason
               })
               |> Repo.update(),
             {:ok, updated} <- recompute_report_status(report),
             {:ok, _} <-
               insert_history(
                 updated,
                 actor,
                 "capa_dibatalkan",
                 report.status,
                 updated.status,
                 reason,
                 updated_capa.description
               ) do
          {:ok, preload_report(updated)}
        end
      end)
    end
  end

  @doc """
  Pernyataan tidak perlu tindakan (k3.manage, beralasan): pengganti
  CAPA agar laporan bisa ditutup, hanya bila tidak ada CAPA aktif.
  """
  def set_no_action(actor, %Report{} = report, statement) do
    report = fresh_report(report)
    statement = trim_or_nil(statement)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_status(report, ~w(tindakan_korektif verifikasi)),
         :ok <- ensure_reason(statement),
         :ok <- ensure_no_active_capa(report) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_report(report, %{status: "verifikasi", no_action_statement: statement}),
             {:ok, _} <-
               insert_history(
                 updated,
                 actor,
                 "tidak_perlu_tindakan",
                 report.status,
                 "verifikasi",
                 statement,
                 nil
               ) do
          {:ok, preload_report(updated)}
        end
      end)
    end
  end

  defp ensure_no_active_capa(report) do
    active? =
      Repo.exists?(
        from c in CorrectiveAction,
          where:
            c.report_id == ^report.id and c.status in ["terbuka", "selesai_menunggu_verifikasi"]
      )

    if active?, do: {:error, :capa_still_active}, else: :ok
  end

  # Status laporan mengikuti CAPA: ada terbuka -> tindakan
  # korektif; semua selesai/dibatalkan -> verifikasi (bila sudah
  # masuk tahap tindakan). Investigasi tidak digeser CAPA awal.
  defp recompute_report_status(%Report{status: status} = report)
       when status in ~w(tindakan_korektif verifikasi) do
    statuses =
      Repo.all(from c in CorrectiveAction, where: c.report_id == ^report.id, select: c.status)

    new_status =
      cond do
        "terbuka" in statuses -> "tindakan_korektif"
        statuses == [] -> status
        true -> "verifikasi"
      end

    if new_status == status,
      do: {:ok, report},
      else: update_report(report, %{status: new_status})
  end

  defp recompute_report_status(report), do: {:ok, report}

  ## Tutup / buka kembali

  @doc """
  Tutup laporan (k3.manage, dari verifikasi): semua CAPA
  terverifikasi/dibatalkan dan minimal satu terverifikasi atau
  pernyataan tidak perlu tindakan. Pelapor dikabari ringkas.
  """
  def close_report(actor, %Report{} = report) do
    report = fresh_report(report)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_status(report, ["verifikasi"]),
         :ok <- ensure_closable(report) do
      now = Attendance.utc_now()

      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_report(report, %{status: "ditutup", closed_at: now, closed_by_id: actor.id}),
             {:ok, _} <-
               insert_history(updated, actor, "ditutup", "verifikasi", "ditutup", nil, nil) do
          notify_reporter(updated, actor, %{
            event_type: "k3_report_closed",
            title: "Laporan K3 Anda ditutup",
            body:
              "Laporan K3 Anda sudah ditindaklanjuti dan ditutup. Terima kasih sudah melapor.",
            dedupe_key: "k3_report_closed:#{updated.id}:#{DateTime.to_unix(now)}"
          })

          {:ok, preload_report(updated)}
        end
      end)
    end
  end

  defp ensure_closable(report) do
    statuses =
      Repo.all(from c in CorrectiveAction, where: c.report_id == ^report.id, select: c.status)

    cond do
      Enum.any?(statuses, &(&1 in ["terbuka", "selesai_menunggu_verifikasi"])) ->
        {:error, :capa_not_verified}

      "terverifikasi" in statuses ->
        :ok

      present?(report.no_action_statement) ->
        :ok

      true ->
        {:error, :capa_required}
    end
  end

  @doc "Buka kembali laporan ditutup (k3.manage, beralasan) ke tindakan korektif."
  def reopen_report(actor, %Report{} = report, reason) do
    report = fresh_report(report)
    reason = trim_or_nil(reason)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_status(report, ["ditutup"]),
         :ok <- ensure_reason(reason) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_report(report, %{
                 status: "tindakan_korektif",
                 closed_at: nil,
                 closed_by_id: nil,
                 reopened_at: Attendance.utc_now(),
                 reopened_by_id: actor.id,
                 reopen_reason: reason
               }),
             {:ok, _} <-
               insert_history(
                 updated,
                 actor,
                 "dibuka_kembali",
                 "ditutup",
                 "tindakan_korektif",
                 reason,
                 nil
               ) do
          {:ok, preload_report(updated)}
        end
      end)
    end
  end

  ## Usulan pelatihan ulang

  @doc """
  Buat usulan pelatihan ulang (k3.manage): katalog wajib kategori
  `keselamatan_k3`, sasaran karyawan/departemen. Tidak otomatis
  mendaftarkan peserta.
  """
  def create_training_recommendation(actor, %Report{} = report, attrs) do
    report = fresh_report(report)
    attrs = stringify_keys(attrs)
    catalog_id = parse_id(attrs["catalog_id"])

    with :ok <- ensure_manage(actor),
         :ok <- ensure_status(report, @open_statuses ++ ["ditutup"]),
         {:ok, _catalog} <- ensure_k3_catalog(catalog_id) do
      changeset =
        %TrainingRecommendation{report_id: report.id, created_by_id: actor.id}
        |> TrainingRecommendation.changeset(%{
          "catalog_id" => catalog_id,
          "employee_id" => parse_id(attrs["employee_id"]),
          "department_id" => parse_id(attrs["department_id"]),
          "note" => trim_or_nil(attrs["note"])
        })

      Notifications.transact(fn ->
        with {:ok, _rec} <- Repo.insert(changeset),
             {:ok, _} <-
               insert_history(
                 report,
                 actor,
                 "usulan_pelatihan",
                 report.status,
                 report.status,
                 nil,
                 nil
               ) do
          {:ok, preload_report(report)}
        end
      end)
    end
  end

  defp ensure_k3_catalog(nil), do: {:error, :catalog_required}

  defp ensure_k3_catalog(catalog_id) do
    case Repo.get(Catalog, catalog_id) do
      %Catalog{category: "keselamatan_k3"} = catalog -> {:ok, catalog}
      %Catalog{} -> {:error, :catalog_not_k3}
      nil -> {:error, :catalog_not_found}
    end
  end

  @doc "Tandai usulan pelatihan sudah ditindaklanjuti manual (k3.manage, beralasan)."
  def mark_training_followed_up(actor, %TrainingRecommendation{} = recommendation, reason) do
    recommendation = Repo.get!(TrainingRecommendation, recommendation.id)
    report = Repo.get!(Report, recommendation.report_id)
    reason = trim_or_nil(reason)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_reason(reason) do
      Notifications.transact(fn ->
        with {:ok, _rec} <-
               recommendation
               |> Ecto.Changeset.change(%{
                 status: "sudah_ditindaklanjuti",
                 followed_up_at: Attendance.utc_now(),
                 followed_up_by_id: actor.id,
                 follow_up_reason: reason
               })
               |> Repo.update(),
             {:ok, _} <-
               insert_history(
                 report,
                 actor,
                 "usulan_pelatihan_ditindaklanjuti",
                 report.status,
                 report.status,
                 reason,
                 nil
               ) do
          {:ok, preload_report(report)}
        end
      end)
    end
  end

  @doc """
  Segarkan status usulan pelatihan: tertandai bila karyawan
  sasaran (atau karyawan departemen sasaran) terdaftar sesi
  katalog itu sesudah tanggal usulan. Mengembalikan jumlah berubah.
  """
  def refresh_training_recommendations(report_id \\ nil) do
    query =
      from r in TrainingRecommendation,
        where: r.status == "diusulkan",
        order_by: [asc: r.id]

    query = if report_id, do: where(query, [r], r.report_id == ^report_id), else: query

    query
    |> Repo.all()
    |> Enum.count(fn recommendation ->
      if training_registered_after?(recommendation) do
        recommendation
        |> Ecto.Changeset.change(%{
          status: "sudah_ditindaklanjuti",
          followed_up_at: Attendance.utc_now(),
          follow_up_reason: "Karyawan sasaran terdaftar sesi katalog ini sesudah usulan."
        })
        |> Repo.update!()

        true
      else
        false
      end
    end)
  end

  defp training_registered_after?(recommendation) do
    base =
      from p in Participant,
        join: s in Session,
        on: s.id == p.session_id,
        where:
          s.catalog_id == ^recommendation.catalog_id and
            p.registered_at >= ^recommendation.inserted_at and
            p.status not in ["batal", "dibatalkan_sesi"]

    cond do
      recommendation.employee_id ->
        Repo.exists?(where(base, [p], p.employee_id == ^recommendation.employee_id))

      recommendation.department_id ->
        Repo.exists?(
          from [p, s] in base,
            join: e in Employee,
            on: e.id == p.employee_id,
            where: e.department_id == ^recommendation.department_id
        )

      true ->
        false
    end
  end

  @doc "Pilihan katalog pelatihan kategori keselamatan_k3 aktif untuk form usulan."
  def k3_catalog_options do
    Repo.all(
      from c in Catalog,
        where: c.category == "keselamatan_k3" and c.active == true,
        order_by: [asc: c.title],
        select: {c.title, c.id}
    )
  end

  @doc "Pilihan akun aktif untuk investigator/penanggung jawab."
  def user_options do
    Repo.all(
      from u in User,
        where: u.status == "aktif",
        order_by: [asc: u.email],
        select: {u.email, u.id}
    )
  end

  ## Definisi keparahan (konfigurasi HR)

  @doc "Definisi keparahan tersimpan, urutan tingkat; bawaan contoh dari migrasi."
  def list_severity_definitions do
    stored =
      Repo.all(from(d in SeverityDefinition))
      |> Map.new(&{&1.severity, &1})

    Enum.map(Report.severities(), fn severity ->
      Map.get(stored, severity) ||
        %SeverityDefinition{severity: severity, definition: default_severity_definition(severity)}
    end)
  end

  defp default_severity_definition(severity) do
    "#{Report.severity_label(severity)} — definisi operasional belum diisi HR/ahli K3. (Contoh — sesuaikan dengan standar perusahaan.)"
  end

  @doc "Sunting definisi keparahan (k3.manage)."
  def update_severity_definition(actor, severity, definition) do
    definition = trim_or_nil(definition)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_severity_value(severity),
         :ok <- ensure_reason(definition) do
      existing =
        Repo.get_by(SeverityDefinition, severity: severity) ||
          %SeverityDefinition{severity: severity}

      existing
      |> SeverityDefinition.changeset(%{severity: severity, definition: definition})
      |> Ecto.Changeset.put_change(:updated_by_id, actor.id)
      |> Repo.insert_or_update()
    end
  end

  defp ensure_severity_value(severity) do
    if severity in Report.severities(), do: :ok, else: {:error, :invalid_severity}
  end

  ## Statistik & panel

  @doc """
  Panel dashboard gate k3.view: belum ditriase, keparahan berat
  terbuka, CAPA lewat tenggat, hari tanpa kecelakaan cedera
  (berdasarkan laporan tercatat), bulan ini per jenis.
  """
  def dashboard_panel(today \\ Attendance.jakarta_today()) do
    %{
      untriaged: count_reports(status: "baru"),
      severe_open:
        Repo.aggregate(
          from(r in Report,
            where:
              r.status in ^@open_statuses and r.severity in ["berat", "fatal", "potensial_berat"]
          ),
          :count
        ),
      overdue_capa: overdue_capa_count(today),
      days_without_injury: days_without_injury(today),
      this_month_by_kind: this_month_by_kind(today),
      external_aging: external_aging_count()
    }
  end

  @doc """
  Hari tanpa kecelakaan cedera sejak insiden cedera terakhir
  tercatat (bukan ditolak). Belum pernah ada = `days: nil`, layar
  menyatakan jujur, tidak mengarang tanggal mulai.
  """
  def days_without_injury(today \\ Attendance.jakarta_today()) do
    last =
      Repo.one(
        from r in Report,
          where: r.kind == "insiden_cedera" and r.status != "ditolak",
          order_by: [desc: r.occurred_at],
          limit: 1,
          select: r.occurred_at
      )

    case last do
      nil ->
        %{days: nil, since: nil, label: "berdasarkan laporan tercatat"}

      occurred_at ->
        since = occurred_at |> Attendance.to_jakarta() |> NaiveDateTime.to_date()

        %{
          days: max(Date.diff(today, since), 0),
          since: since,
          label: "berdasarkan laporan tercatat"
        }
    end
  end

  @doc """
  Statistik HR: tren 12 bulan per jenis, per keparahan, per
  departemen, akar masalah terbanyak, rata-rata hari triase->tutup,
  total hari kerja hilang, rasio near-miss : insiden.
  """
  def statistics(today \\ Attendance.jakarta_today()) do
    %{
      days_without_injury: days_without_injury(today),
      trend_12_months: trend_12_months(today),
      by_kind: counts_by(:kind),
      by_severity: counts_by(:severity),
      by_department: counts_by_department(),
      root_causes: root_cause_counts(),
      avg_triage_to_close_days: avg_triage_to_close_days(),
      total_lost_workdays:
        Repo.one(from v in Victim, select: coalesce(sum(v.lost_workdays), 0)) || 0,
      near_miss_ratio: near_miss_ratio(),
      overdue_capa: overdue_capa_count(today),
      untriaged: count_reports(status: "baru"),
      external_aging: external_aging_count()
    }
  end

  defp counts_by(field) do
    Repo.all(
      from r in Report,
        where: r.status != "ditolak",
        group_by: field(r, ^field),
        select: {field(r, ^field), count(r.id)}
    )
    |> Map.new()
  end

  defp counts_by_department do
    Repo.all(
      from r in Report,
        left_join: d in Department,
        on: d.id == r.department_id,
        where: r.status != "ditolak",
        group_by: d.name,
        order_by: [desc: count(r.id)],
        select: {d.name, count(r.id)}
    )
    |> Enum.map(fn {name, count} -> %{department: name || "Tanpa departemen", count: count} end)
  end

  defp root_cause_counts do
    Repo.all(from i in Investigation, select: i.root_causes)
    |> List.flatten()
    |> Enum.frequencies()
    |> Enum.map(fn {cause, count} -> %{root_cause: cause, count: count} end)
    |> Enum.sort_by(&{-&1.count, &1.root_cause})
  end

  defp avg_triage_to_close_days do
    pairs =
      Repo.all(
        from r in Report,
          where: r.status == "ditutup" and not is_nil(r.triaged_at) and not is_nil(r.closed_at),
          select: {r.triaged_at, r.closed_at}
      )

    case pairs do
      [] ->
        nil

      pairs ->
        total =
          Enum.reduce(pairs, 0, fn {triaged, closed}, acc ->
            acc + DateTime.diff(closed, triaged, :second) / 86_400
          end)

        Float.round(total / length(pairs), 1)
    end
  end

  @doc "Rasio near-miss : insiden (indikator budaya lapor)."
  def near_miss_ratio do
    near_miss = count_reports(kind: "near_miss")

    incidents =
      Repo.aggregate(
        from(r in Report,
          where: r.kind in ["insiden_cedera", "insiden_kerusakan"] and r.status != "ditolak"
        ),
        :count
      )

    %{
      near_miss: near_miss,
      incidents: incidents,
      ratio: if(incidents > 0, do: Float.round(near_miss / incidents, 2))
    }
  end

  defp trend_12_months(today) do
    first = today |> Date.beginning_of_month() |> shift_months(-11)

    reports =
      Repo.all(
        from r in Report,
          where: r.status != "ditolak",
          select: {r.kind, r.occurred_at}
      )

    counts =
      Enum.reduce(reports, %{}, fn {kind, occurred_at}, acc ->
        month =
          occurred_at
          |> Attendance.to_jakarta()
          |> NaiveDateTime.to_date()
          |> Date.beginning_of_month()

        Map.update(acc, {month, kind}, 1, &(&1 + 1))
      end)

    Enum.map(0..11, fn offset ->
      month = shift_months(first, offset)
      by_kind = Map.new(Report.kinds(), fn kind -> {kind, Map.get(counts, {month, kind}, 0)} end)

      %{
        month: month,
        label: Calendar.strftime(month, "%b %Y"),
        by_kind: by_kind,
        total: by_kind |> Map.values() |> Enum.sum()
      }
    end)
  end

  defp shift_months(%Date{year: year, month: month}, offset) do
    total = year * 12 + (month - 1) + offset
    Date.new!(div(total, 12), rem(total, 12) + 1, 1)
  end

  defp this_month_by_kind(today) do
    first = Date.beginning_of_month(today)
    from = first |> NaiveDateTime.new!(~T[00:00:00]) |> Attendance.jakarta_to_utc()

    Repo.all(
      from r in Report,
        where: r.status != "ditolak" and r.occurred_at >= ^from,
        group_by: r.kind,
        select: {r.kind, count(r.id)}
    )
    |> Map.new()
  end

  defp count_reports(status: status) do
    Repo.aggregate(from(r in Report, where: r.status == ^status), :count)
  end

  defp count_reports(kind: kind) do
    Repo.aggregate(
      from(r in Report, where: r.kind == ^kind and r.status != "ditolak"),
      :count
    )
  end

  defp overdue_capa_count(today) do
    Repo.aggregate(
      from(c in CorrectiveAction, where: c.status == "terbuka" and c.due_on < ^today),
      :count
    )
  end

  defp external_aging_count(now \\ Attendance.utc_now()) do
    cutoff = DateTime.add(now, -3 * 86_400, :second)

    Repo.aggregate(
      from(r in Report,
        where:
          r.external_report_status == "perlu_belum" and not is_nil(r.external_flagged_at) and
            r.external_flagged_at < ^cutoff
      ),
      :count
    )
  end

  ## Laporan export (tanpa medis/pelapor/saksi/uraian)

  @doc """
  Entri laporan export K3: daftar ringkas + CAPA + ringkasan
  statistik. TANPA nama korban, bagian tubuh, nama pelapor, nama
  saksi, uraian bebas laporan/investigasi. Akar masalah kategori
  boleh.
  """
  def report_entries(filters \\ %{}) do
    reports = list_reports(filters)
    report_ids = Enum.map(reports, & &1.id)

    root_causes =
      Repo.all(
        from i in Investigation,
          where: i.report_id in ^report_ids,
          select: {i.report_id, i.root_causes, i.primary_root_cause}
      )
      |> Map.new(fn {id, causes, primary} -> {id, %{causes: causes, primary: primary}} end)

    capas =
      Repo.all(
        from c in CorrectiveAction,
          where: c.report_id in ^report_ids,
          order_by: [asc: c.due_on, asc: c.id],
          preload: [:assignee_employee, :assignee_user, report: :department]
      )

    %{reports: reports, root_causes: root_causes, capas: capas}
  end

  ## Pengingat Reminders

  @doc """
  Pengingat harian K3 (worker Reminders): triase lewat 1x24 jam,
  investigasi lewat tenggat, CAPA H-3/H-1/lewat, lapor eksternal
  perlu_belum menua >3 hari. Dedupe bucket pola modul lain, isi
  netral tanpa korban/pelapor.
  """
  def send_reminders(today \\ Attendance.jakarta_today(), now \\ Attendance.utc_now()) do
    %{
      triage_overdue: triage_reminders(now),
      investigation_overdue: investigation_reminders(today),
      capa: capa_reminders(today),
      external_aging: external_reminders(now)
    }
  end

  defp triage_reminders(now) do
    cutoff = DateTime.add(now, -86_400, :second)

    reports =
      Repo.all(
        from r in Report,
          where: r.status == "baru" and r.inserted_at < ^cutoff,
          order_by: [asc: r.inserted_at],
          preload: [:department]
      )

    Enum.map(reports, fn report ->
      bucket = min(div(DateTime.diff(now, report.inserted_at, :second), 86_400), 7)

      notify_manage(report, %{
        title: "Laporan K3 belum ditriase > 1x24 jam",
        body:
          neutral_body(
            report,
            "Laporan #{Report.kind_label(report.kind)} belum ditriase melewati target 1x24 jam."
          ),
        dedupe_key: "k3_reminder:triage:#{report.id}:#{bucket}"
      })
    end)
    |> Notifications.merge_results()
  end

  defp investigation_reminders(today) do
    reports =
      Repo.all(
        from r in Report,
          where:
            r.status in ["triase", "investigasi"] and not is_nil(r.investigation_due_on) and
              r.investigation_due_on < ^today,
          order_by: [asc: r.investigation_due_on],
          preload: [:department]
      )

    Enum.map(reports, fn report ->
      bucket = min(div(Date.diff(today, report.investigation_due_on), 7), 4)

      result =
        notify_manage(report, %{
          title: "Investigasi K3 lewat tenggat",
          body:
            neutral_body(
              report,
              "Investigasi laporan #{Report.kind_label(report.kind)} melewati tenggat #{format_date(report.investigation_due_on)}."
            ),
          dedupe_key:
            "k3_reminder:investigation:#{report.id}:#{report.investigation_due_on}:#{bucket}"
        })

      investigator_result =
        if report.investigator_user_id do
          {:ok, result} =
            Notifications.notify([report.investigator_user_id], %{
              event_type: "k3_reminder",
              category: "k3",
              title: "Investigasi K3 lewat tenggat",
              body:
                neutral_body(
                  report,
                  "Investigasi laporan #{Report.kind_label(report.kind)} melewati tenggat #{format_date(report.investigation_due_on)}."
                ),
              email_body:
                neutral_body(
                  report,
                  "Investigasi laporan #{Report.kind_label(report.kind)} melewati tenggat #{format_date(report.investigation_due_on)}."
                ),
              path: "/hr/k3/#{report.id}",
              entity_type: "k3_report",
              entity_id: report.id,
              dedupe_key:
                "k3_reminder:investigation:#{report.id}:#{report.investigation_due_on}:#{bucket}"
            })

          Map.put(result, :skipped_without_account, 0)
        else
          %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
        end

      Notifications.merge_results([result, investigator_result])
    end)
    |> Notifications.merge_results()
  end

  defp capa_reminders(today) do
    capas =
      Repo.all(
        from c in CorrectiveAction,
          where: c.status == "terbuka" and c.due_on <= ^Date.add(today, 3),
          order_by: [asc: c.due_on, asc: c.id],
          preload: [:assignee_employee, report: :department]
      )

    Enum.map(capas, fn capa ->
      days_left = Date.diff(capa.due_on, today)

      bucket =
        cond do
          days_left == 3 -> "h3"
          days_left == 1 -> "h1"
          days_left == 0 -> "h0"
          days_left < 0 -> "lewat#{min(div(-days_left, 7), 4)}"
          true -> nil
        end

      if bucket do
        body =
          "Tindakan korektif K3 tenggat #{format_date(capa.due_on)}" <>
            if(days_left < 0, do: " sudah lewat tenggat.", else: " (#{days_left} hari lagi).")

        attrs = %{
          event_type: "k3_reminder",
          category: "k3",
          title: "Pengingat tindakan korektif K3",
          body: body,
          email_body: body,
          path: "/lapor-k3",
          entity_type: "k3_corrective_action",
          entity_id: capa.id,
          dedupe_key: "k3_reminder:capa:#{capa.id}:#{capa.due_on}:#{bucket}"
        }

        assignee_result =
          case capa_assignee_user_id(capa) do
            nil ->
              %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 1}

            user_id ->
              {:ok, result} = Notifications.notify([user_id], attrs)
              Map.put(result, :skipped_without_account, 0)
          end

        manage_result =
          if days_left < 0 or days_left == 1 do
            notify_manage(capa.report, %{
              title: "Pengingat tindakan korektif K3",
              body: neutral_body(capa.report, body),
              dedupe_key: "k3_reminder:capa:#{capa.id}:#{capa.due_on}:#{bucket}"
            })
          else
            %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
          end

        Notifications.merge_results([assignee_result, manage_result])
      else
        %{created: 0, skipped_duplicate: 0, skipped_inactive: 0, skipped_without_account: 0}
      end
    end)
    |> Notifications.merge_results()
  end

  defp external_reminders(now) do
    cutoff = DateTime.add(now, -3 * 86_400, :second)

    reports =
      Repo.all(
        from r in Report,
          where:
            r.external_report_status == "perlu_belum" and not is_nil(r.external_flagged_at) and
              r.external_flagged_at < ^cutoff,
          order_by: [asc: r.external_flagged_at],
          preload: [:department]
      )

    Enum.map(reports, fn report ->
      bucket = min(div(DateTime.diff(now, report.external_flagged_at, :second), 7 * 86_400), 4)

      notify_manage(report, %{
        title: "Pelaporan eksternal K3 belum ditindaklanjuti",
        body:
          neutral_body(
            report,
            "Laporan #{Report.kind_label(report.kind)} ditandai perlu ditindaklanjuti pelaporan eksternal dan belum berubah > 3 hari."
          ),
        dedupe_key: "k3_reminder:external:#{report.id}:#{bucket}"
      })
    end)
    |> Notifications.merge_results()
  end

  defp notify_manage(report, attrs) do
    Events.notify_permission_holders("k3.manage", %{
      event_type: "k3_reminder",
      category: "k3",
      title: attrs.title,
      body: attrs.body,
      email_body: attrs.body,
      path: "/hr/k3/#{report.id}",
      entity_type: "k3_report",
      entity_id: report.id,
      dedupe_key: attrs.dedupe_key
    })
  end

  defp capa_assignee_user_id(%CorrectiveAction{assignee_user_id: user_id})
       when is_integer(user_id),
       do: user_id

  defp capa_assignee_user_id(%CorrectiveAction{assignee_employee_id: employee_id})
       when is_integer(employee_id),
       do: Notifications.active_user_id_for_employee(employee_id)

  defp capa_assignee_user_id(_capa), do: nil

  ## Notifikasi pembantu

  # Isi netral: jenis + departemen + ID saja. Tanpa nama korban,
  # rincian cedera, nama pelapor, area rinci, atau foto.
  defp neutral_body(report, text) do
    department =
      case report.department do
        %Department{name: name} -> name
        _ -> department_name(report.department_id)
      end

    suffix = if department, do: " Departemen #{department}.", else: ""
    "#{text}#{suffix} (Laporan K3 ##{report.id})"
  end

  defp department_name(nil), do: nil

  defp department_name(department_id) do
    Repo.one(from d in Department, where: d.id == ^department_id, select: d.name)
  end

  defp notify_reporter(report, actor, attrs) do
    if report.reporter_user_id && report.reporter_user_id != actor.id do
      Notifications.notify([report.reporter_user_id], %{
        event_type: attrs.event_type,
        category: "k3",
        title: attrs.title,
        body: attrs.body,
        email_body: attrs.body,
        path: "/lapor-k3",
        entity_type: "k3_report",
        entity_id: report.id,
        dedupe_key: attrs.dedupe_key
      })
    else
      {:ok, %{created: 0, skipped_duplicate: 0, skipped_inactive: 0}}
    end
  end

  defp notify_capa_assignee(capa, actor, attrs) do
    case capa_assignee_user_id(capa) do
      nil ->
        {:ok, %{created: 0, skipped_duplicate: 0, skipped_inactive: 0}}

      user_id ->
        if user_id == actor.id do
          {:ok, %{created: 0, skipped_duplicate: 0, skipped_inactive: 0}}
        else
          Notifications.notify([user_id], %{
            event_type: attrs.event_type,
            category: "k3",
            title: attrs.title,
            body: attrs.body,
            email_body: attrs.body,
            path: "/lapor-k3",
            entity_type: "k3_corrective_action",
            entity_id: capa.id,
            dedupe_key: attrs.dedupe_key
          })
        end
    end
  end

  ## Pembantu umum

  @doc "Format tanggal Indonesia singkat untuk layar/notifikasi."
  def format_date(nil), do: "-"
  def format_date(%Date{} = date), do: Calendar.strftime(date, "%d %b %Y")

  @doc "Format waktu kejadian WIB untuk layar."
  def format_datetime(nil), do: "-"

  def format_datetime(%DateTime{} = datetime) do
    datetime
    |> Attendance.to_jakarta()
    |> Calendar.strftime("%d %b %Y %H.%M WIB")
  end

  defp fresh_report(%Report{id: id}), do: Repo.get!(Report, id) |> Repo.preload(:department)

  defp update_report(report, changes) do
    report |> Ecto.Changeset.change(changes) |> Repo.update()
  end

  defp insert_history(report, actor, action, from_status, to_status, reason, detail) do
    %History{}
    |> History.changeset(%{
      report_id: report.id,
      actor_user_id: actor && actor.id,
      action: action,
      from_status: from_status,
      to_status: to_status,
      reason: reason,
      detail: detail
    })
    |> Repo.insert()
  end

  defp ensure_manage(actor) do
    if can_manage?(actor), do: :ok, else: {:error, :unauthorized}
  end

  defp ensure_full(actor, report) do
    if access(actor, report).full, do: :ok, else: {:error, :unauthorized}
  end

  defp ensure_manage_or_investigator(actor, report) do
    if can_manage?(actor) or report.investigator_user_id == actor.id do
      if match?(%User{status: "aktif"}, actor), do: :ok, else: {:error, :unauthorized}
    else
      {:error, :unauthorized}
    end
  end

  defp ensure_status(%Report{status: status}, allowed) do
    if status in allowed, do: :ok, else: {:error, :invalid_status}
  end

  defp ensure_capa_status(%CorrectiveAction{status: status}, allowed) do
    if status in allowed, do: :ok, else: {:error, :invalid_status}
  end

  defp ensure_kind(kind) do
    if kind in Report.kinds(), do: :ok, else: {:error, :invalid_kind}
  end

  defp ensure_severity(kind, severity) do
    if severity in Report.severities_for_kind(kind),
      do: :ok,
      else: {:error, :invalid_severity}
  end

  defp ensure_classification_reason(report, kind, reason) do
    if kind != report.kind and not present?(reason) do
      {:error, :classification_reason_required}
    else
      :ok
    end
  end

  defp ensure_external(external) do
    if external in Report.external_statuses(), do: :ok, else: {:error, :invalid_external_status}
  end

  defp ensure_reason(reason) do
    if present?(reason), do: :ok, else: {:error, :reason_required}
  end

  defp ensure_evidence(note, files) do
    if present?(note) or (is_list(files) and files != []),
      do: :ok,
      else: {:error, :evidence_required}
  end

  defp ensure_capa_executor(actor, capa) do
    employee = employee_for_user(actor)

    cond do
      not match?(%User{status: "aktif"}, actor) -> {:error, :unauthorized}
      can_manage?(actor) -> :ok
      capa.assignee_user_id == actor.id -> :ok
      employee && capa.assignee_employee_id == employee.id -> :ok
      true -> {:error, :unauthorized}
    end
  end

  defp ensure_not_executor(actor, capa) do
    if actor.id == capa.completed_by_id or actor.id == capa.assignee_user_id do
      {:error, :verifier_is_executor}
    else
      :ok
    end
  end

  defp ensure_decision("terima", _reason), do: :ok
  defp ensure_decision("tolak", reason), do: ensure_reason(reason)
  defp ensure_decision(_decision, _reason), do: {:error, :invalid_decision}

  defp ensure_valid(changeset) do
    if changeset.valid?, do: :ok, else: {:error, %{changeset | action: :insert}}
  end

  defp parse_optional_user(nil), do: {:ok, nil}
  defp parse_optional_user(""), do: {:ok, nil}

  defp parse_optional_user(value) do
    case parse_id(value) do
      nil ->
        {:error, :investigator_not_found}

      id ->
        case Repo.get(User, id) do
          %User{status: "aktif"} -> {:ok, id}
          _ -> {:error, :investigator_not_found}
        end
    end
  end

  defp user_id_for_employee(nil), do: nil

  defp user_id_for_employee(employee_id) do
    Repo.one(from e in Employee, where: e.id == ^employee_id, select: e.user_id)
  end

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(String.trim(id)) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp parse_id(_id), do: nil

  defp parse_integer(value) when is_integer(value), do: value
  defp parse_integer(nil), do: nil
  defp parse_integer(""), do: nil

  defp parse_integer(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp parse_integer(_value), do: nil

  defp parse_date(%Date{} = date), do: date
  defp parse_date(nil), do: nil
  defp parse_date(""), do: nil

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(String.trim(value)) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp parse_date(_value), do: nil

  defp stringify_keys(attrs) when is_map(attrs) do
    Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
  end

  defp stringify_keys(_attrs), do: %{}

  defp trim_or_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_or_nil(_value), do: nil

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp truthy?(value), do: value in [true, "true", "1", "on", "yes"]
end
