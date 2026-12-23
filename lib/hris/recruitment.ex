defmodule Hris.Recruitment do
  @moduledoc """
  Rekrutmen (FR-12 Sprint 14, disetujui Riszkhy 21 Des 2026).

  Keputusan mengikat: OI-24 halaman publik pelamar daftar sendiri
  tanpa akun + HR input manual; OI-26 pipeline baku
  Lamar -> Screening -> Interview -> Tes -> Offer -> Diterima,
  Tes mencatat skor, Ditolak dari tahap mana pun beralasan.
  Default usulan yang diterima: OI-25 sumber daftar tetap, OI-27
  nominal offer dicatat khusus `recruitment.manage` (tidak masuk
  export/notifikasi, tidak otomatis jadi gaji payroll), OI-28
  retensi tombstone tanpa hapus otomatis.

  Keamanan publik: rate limit + honeypot + waktu isi minimum di
  controller; di konteks: consent tercatat berversi, CV
  pdf/jpg/png/webp maks 10 MB magic bytes (validator dokumen
  Sprint 13), upload diblokir produksi bila storage belum S3,
  duplikat ditegakkan partial unique index, query publik kolom
  terbatas tersendiri.

  Semua perubahan bisnis + notifikasi satu transaksi
  (`Hris.Notifications.transact/1`), broadcast sesudah commit.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Hris.Accounts.User
  alias Hris.Attendance
  alias Hris.Attendance.Storage
  alias Hris.Authorization
  alias Hris.Documents
  alias Hris.Documents.EmployeeDocument
  alias Hris.Employees.Employee
  alias Hris.Notifications

  alias Hris.Recruitment.{
    AccessLog,
    Applicant,
    ApplicantEmailDelivery,
    Application,
    ApplicationTest,
    Interview,
    JobOffer,
    JobOpening,
    StageHistory
  }

  alias Hris.Recruitment.Workers.ApplicantEmail
  alias Hris.Repo

  @consent_text_version "2026-12-21-v1"
  @consent_text "Saya menyetujui data dan CV saya diproses untuk keperluan " <>
                  "rekrutmen posisi ini, disimpan selama proses seleksi dan " <>
                  "untuk referensi lowongan berikutnya, dan dapat dihapus atas " <>
                  "permintaan saya ke HR."

  def consent_text, do: @consent_text
  def consent_text_version, do: @consent_text_version
  def stages, do: Application.stages()
  def pipeline, do: Application.pipeline()
  def sources, do: Application.sources()
  def rejection_categories, do: Application.rejection_categories()
  def stage_label(stage), do: Application.stage_label(stage)
  def source_label(source), do: Application.source_label(source)

  def rejection_category_label(category),
    do: Application.rejection_category_label(category)

  def opening_status_label(status), do: JobOpening.status_label(status)

  def can_view?(actor),
    do:
      Authorization.can?(actor, "recruitment.view") or
        Authorization.can?(actor, "recruitment.manage")

  def can_manage?(actor), do: Authorization.can?(actor, "recruitment.manage")

  defp ensure_manage(actor), do: if(can_manage?(actor), do: :ok, else: {:error, :unauthorized})

  ## Lowongan (HR)

  @doc """
  Daftar lowongan HR + hitungan pelamar per tahap + terkonversi.
  Filter: `:status`, `:department_id`, `:search`.
  """
  def list_openings(opts \\ []) do
    openings =
      JobOpening
      |> filter_opening_status(opts[:status])
      |> filter_opening_department(opts[:department_id])
      |> filter_opening_search(opts[:search])
      |> order_by([o], desc: o.inserted_at, desc: o.id)
      |> preload([:department, :position])
      |> Repo.all()

    counts = stage_counts(Enum.map(openings, & &1.id))
    converted = converted_counts(Enum.map(openings, & &1.id))

    Enum.map(openings, fn opening ->
      %{
        opening: opening,
        stage_counts: Map.get(counts, opening.id, %{}),
        converted_count: Map.get(converted, opening.id, 0),
        total: counts |> Map.get(opening.id, %{}) |> Map.values() |> Enum.sum()
      }
    end)
  end

  defp filter_opening_status(query, status) when status in ~w(draf dibuka ditutup selesai),
    do: where(query, [o], o.status == ^status)

  defp filter_opening_status(query, _status), do: query

  defp filter_opening_department(query, department_id) when is_integer(department_id),
    do: where(query, [o], o.department_id == ^department_id)

  defp filter_opening_department(query, _department_id), do: query

  defp filter_opening_search(query, search) when is_binary(search) and search != "" do
    pattern = "%" <> String.replace(search, ["%", "_"], "") <> "%"
    where(query, [o], ilike(o.title, ^pattern))
  end

  defp filter_opening_search(query, _search), do: query

  defp stage_counts([]), do: %{}

  defp stage_counts(opening_ids) do
    Repo.all(
      from a in Application,
        where: a.job_opening_id in ^opening_ids,
        group_by: [a.job_opening_id, a.stage],
        select: {a.job_opening_id, a.stage, count(a.id)}
    )
    |> Enum.group_by(&elem(&1, 0), fn {_id, stage, count} -> {stage, count} end)
    |> Map.new(fn {id, pairs} -> {id, Map.new(pairs)} end)
  end

  defp converted_counts([]), do: %{}

  defp converted_counts(opening_ids) do
    Repo.all(
      from a in Application,
        where: a.job_opening_id in ^opening_ids and not is_nil(a.converted_employee_id),
        group_by: a.job_opening_id,
        select: {a.job_opening_id, count(a.id)}
    )
    |> Map.new()
  end

  def get_opening(id) do
    case parse_id(id) do
      nil -> nil
      int -> JobOpening |> Repo.get(int) |> preload_opening()
    end
  end

  defp preload_opening(nil), do: nil
  defp preload_opening(opening), do: Repo.preload(opening, [:department, :position])

  def change_opening(opening, attrs \\ %{}), do: JobOpening.changeset(opening, attrs)

  def create_opening(actor, attrs) do
    with :ok <- ensure_manage(actor) do
      %JobOpening{created_by_id: actor.id}
      |> JobOpening.changeset(stringify_keys(attrs))
      |> Repo.insert()
      |> preload_result_opening()
    end
  end

  def update_opening(actor, %JobOpening{} = opening, attrs) do
    with :ok <- ensure_manage(actor),
         :ok <- ensure_opening_not_finished(opening) do
      opening
      |> JobOpening.changeset(stringify_keys(attrs))
      |> Repo.update()
      |> preload_result_opening()
    end
  end

  defp preload_result_opening({:ok, opening}), do: {:ok, preload_opening(opening)}
  defp preload_result_opening(error), do: error

  @doc "Hapus lowongan: hanya draf tanpa lamaran; selain itu tutup/selesaikan."
  def delete_opening(actor, %JobOpening{} = opening) do
    with :ok <- ensure_manage(actor) do
      cond do
        opening.status != "draf" ->
          {:error, :opening_not_draft}

        Repo.exists?(from a in Application, where: a.job_opening_id == ^opening.id) ->
          {:error, :opening_has_applications}

        true ->
          Repo.delete(opening)
      end
    end
  end

  @doc """
  Transisi status lowongan: draf->dibuka, dibuka->ditutup,
  ditutup->dibuka, dibuka/ditutup->selesai. Selesai tidak bisa
  dibuka kembali.
  """
  def transition_opening(actor, %JobOpening{} = opening, to_status) do
    allowed = %{
      "draf" => ["dibuka", "selesai"],
      "dibuka" => ["ditutup", "selesai"],
      "ditutup" => ["dibuka", "selesai"],
      "selesai" => []
    }

    with :ok <- ensure_manage(actor) do
      if to_status in Map.get(allowed, opening.status, []) do
        now = Attendance.utc_now()

        changes =
          %{status: to_status}
          |> maybe_put(to_status == "dibuka" and is_nil(opening.published_at), :published_at, now)
          |> maybe_put(to_status in ["ditutup", "selesai"], :closed_at, now)

        opening
        |> Ecto.Changeset.change(changes)
        |> Repo.update()
        |> preload_result_opening()
      else
        {:error, :invalid_opening_transition}
      end
    end
  end

  defp maybe_put(map, true, key, value), do: Map.put(map, key, value)
  defp maybe_put(map, false, _key, _value), do: map

  defp ensure_opening_not_finished(%JobOpening{status: "selesai"}),
    do: {:error, :opening_finished}

  defp ensure_opening_not_finished(_opening), do: :ok

  @doc "True bila lowongan menerima lamaran publik pada `today` (Jakarta)."
  def public_open?(%JobOpening{} = opening, today \\ Attendance.jakarta_today()) do
    opening.status == "dibuka" and
      (is_nil(opening.opens_on) or Date.compare(today, opening.opens_on) != :lt) and
      (is_nil(opening.closes_on) or Date.compare(today, opening.closes_on) != :gt)
  end

  def past_close_date?(%JobOpening{closes_on: nil}, _today), do: false

  def past_close_date?(%JobOpening{} = opening, today),
    do: opening.status == "dibuka" and Date.compare(today, opening.closes_on) == :gt

  ## Halaman publik (query kolom terbatas tersendiri)

  @doc "Lowongan publik yang sedang dibuka: hanya kolom publik."
  def list_public_openings(today \\ Attendance.jakarta_today()) do
    Repo.all(
      from o in JobOpening,
        left_join: d in assoc(o, :department),
        left_join: p in assoc(o, :position),
        where:
          o.status == "dibuka" and
            (is_nil(o.opens_on) or o.opens_on <= ^today) and
            (is_nil(o.closes_on) or o.closes_on >= ^today),
        order_by: [asc: o.closes_on, asc: o.title],
        select: %{
          id: o.id,
          title: o.title,
          department_name: d.name,
          position_name: p.name,
          employment_status: o.employment_status,
          opens_on: o.opens_on,
          closes_on: o.closes_on
        }
    )
  end

  @doc "Detail lowongan publik, atau nil (404) untuk draf/ditutup/lewat tanggal."
  def get_public_opening(id, today \\ Attendance.jakarta_today()) do
    case parse_id(id) do
      nil ->
        nil

      int ->
        Repo.one(
          from o in JobOpening,
            left_join: d in assoc(o, :department),
            left_join: p in assoc(o, :position),
            where:
              o.id == ^int and o.status == "dibuka" and
                (is_nil(o.opens_on) or o.opens_on <= ^today) and
                (is_nil(o.closes_on) or o.closes_on >= ^today),
            select: %{
              id: o.id,
              title: o.title,
              department_name: d.name,
              position_name: p.name,
              employment_status: o.employment_status,
              description: o.description,
              qualifications: o.qualifications,
              opens_on: o.opens_on,
              closes_on: o.closes_on
            }
        )
    end
  end

  ## Lamaran publik & manual

  @doc """
  Submit lamaran publik (tanpa akun). `attrs`: name/email/phone/
  cover_note/consent ("true" wajib). `file`: CV wajib
  `%{binary, content_type, filename}`.

  Rate limit/honeypot/waktu-isi ditegakkan controller sebelum
  memanggil ini (submit gagal validasi tetap terhitung di sana).
  """
  def apply_public(opening_id, attrs, file) do
    attrs = stringify_keys(attrs)
    opening = get_opening(opening_id)

    cond do
      is_nil(opening) or not public_open?(opening) ->
        {:error, :opening_closed}

      attrs["consent"] not in ["true", true] ->
        {:error, :consent_required}

      storage_blocked?() ->
        {:error, :storage_not_configured}

      true ->
        create_application(opening, attrs, file,
          source: "halaman_publik",
          consent_source: "publik",
          consent_by_id: nil,
          created_by_id: nil,
          actor: nil,
          cv_required: true
        )
    end
  end

  @doc """
  Lamaran manual HR ke lowongan belum selesai (termasuk ditutup?
  tidak — manual pun berhenti saat ditutup; draf/dibuka boleh).
  CV opsional; HR wajib menyatakan persetujuan pelamar.
  """
  def apply_manual(actor, %JobOpening{} = opening, attrs, file) do
    attrs = stringify_keys(attrs)

    with :ok <- ensure_manage(actor) do
      cond do
        opening.status not in ["draf", "dibuka"] ->
          {:error, :opening_closed}

        attrs["consent"] not in ["true", true] ->
          {:error, :consent_required}

        not is_nil(file) and storage_blocked?() ->
          {:error, :storage_not_configured}

        true ->
          source = attrs["source"]

          if source in (Application.sources() -- ["halaman_publik"]) do
            create_application(opening, attrs, file,
              source: source,
              consent_source: "manual_hr",
              consent_by_id: actor.id,
              created_by_id: actor.id,
              actor: actor,
              cv_required: false
            )
          else
            {:error, :invalid_source}
          end
      end
    end
  end

  defp create_application(opening, attrs, file, opts) do
    applicant_changeset =
      Applicant.changeset(%Applicant{}, %{
        "name" => attrs["name"],
        "email" => attrs["email"],
        "phone" => attrs["phone"]
      })

    application_changeset =
      Application.changeset(%Application{}, %{
        "source" => opts[:source],
        "cover_note" => attrs["cover_note"]
      })

    cond do
      not applicant_changeset.valid? ->
        {:error, applicant_changeset}

      not application_changeset.valid? ->
        {:error, application_changeset}

      true ->
        email = Ecto.Changeset.get_field(applicant_changeset, :email)

        with :ok <- ensure_no_active_duplicate(email, opening.id),
             {:ok, validated} <- validate_cv(file, opts[:cv_required]) do
          store_cv_and_insert(
            opening,
            applicant_changeset,
            application_changeset,
            validated,
            opts
          )
        end
    end
  end

  defp validate_cv(nil, true), do: {:error, :document_file_required}
  defp validate_cv(nil, false), do: {:ok, nil}

  defp validate_cv(file, _required) do
    case Documents.validate_file(file) do
      {:ok, validated} -> {:ok, validated}
      {:error, reason} -> {:error, reason}
    end
  end

  defp ensure_no_active_duplicate(email, opening_id) do
    exists =
      Repo.exists?(
        from a in Application,
          join: ap in Applicant,
          on: ap.id == a.applicant_id,
          where:
            ap.email == ^email and is_nil(ap.deleted_at) and
              a.job_opening_id == ^opening_id and a.stage != "ditolak"
      )

    if exists, do: {:error, :duplicate_application}, else: :ok
  end

  defp store_cv_and_insert(opening, applicant_changeset, application_changeset, validated, opts) do
    # Kunci butuh applicant_id; alokasikan id pelamar lebih dulu
    # supaya kunci berbentuk recruitment/cv/{applicant_id}/...
    applicant_id = next_id("applicants")

    storage_key =
      if validated do
        ext =
          validated.filename |> Path.extname() |> String.trim_leading(".") |> String.downcase()

        unique = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
        "recruitment/cv/#{applicant_id}/#{unique}.#{ext}"
      end

    insert = fn ->
      Notifications.transact(fn ->
        with {:ok, applicant} <- upsert_applicant(applicant_changeset, applicant_id),
             {:ok, application} <-
               insert_application(
                 opening,
                 applicant,
                 application_changeset,
                 validated,
                 storage_key,
                 opts
               ) do
          insert_stage_history!(application, nil, "lamar", opts[:actor], nil)
          notify_application_created(application, opening, applicant, opts[:actor])
          enqueue_applicant_email!(application, applicant)
          {:ok, preload_application(application)}
        end
      end)
    end

    cond do
      is_nil(validated) ->
        insert.()

      true ->
        case Storage.put(storage_key, validated.binary, validated.content_type) do
          :ok ->
            case insert.() do
              {:ok, application} ->
                {:ok, application}

              {:error, reason} ->
                Storage.delete(storage_key)
                {:error, normalize_insert_error(reason)}
            end

          {:error, reason} ->
            {:error, {:storage_failed, reason}}
        end
    end
  end

  defp normalize_insert_error(%Ecto.Changeset{} = changeset) do
    if duplicate_changeset?(changeset), do: :duplicate_application, else: changeset
  end

  defp normalize_insert_error(reason), do: reason

  defp duplicate_changeset?(changeset) do
    Enum.any?(changeset.errors, fn {_field, {_msg, opts}} ->
      Keyword.get(opts, :constraint_name) ==
        "applications_one_active_per_applicant_opening"
    end)
  end

  defp upsert_applicant(changeset, allocated_id) do
    email = Ecto.Changeset.get_field(changeset, :email)
    name = Ecto.Changeset.get_field(changeset, :name)
    phone = Ecto.Changeset.get_field(changeset, :phone)

    case Repo.one(from ap in Applicant, where: ap.email == ^email and is_nil(ap.deleted_at)) do
      %Applicant{} = existing ->
        # Identitas menyatu; nama/telepon diperbarui isian terbaru.
        existing
        |> Applicant.changeset(%{"name" => name, "email" => email, "phone" => phone})
        |> Repo.update()

      nil ->
        changeset
        |> Ecto.Changeset.put_change(:id, allocated_id)
        |> Repo.insert()
        |> case do
          {:ok, applicant} ->
            {:ok, applicant}

          {:error, changeset} ->
            # Balapan email sama: ambil baris yang menang.
            if Keyword.has_key?(changeset.errors, :email) do
              case Repo.one(
                     from ap in Applicant,
                       where: ap.email == ^email and is_nil(ap.deleted_at)
                   ) do
                %Applicant{} = existing -> {:ok, existing}
                nil -> {:error, changeset}
              end
            else
              {:error, changeset}
            end
        end
    end
  end

  defp insert_application(opening, applicant, changeset, validated, storage_key, opts) do
    application = %Application{
      applicant_id: applicant.id,
      job_opening_id: opening.id,
      stage: "lamar",
      cv_storage_key: storage_key,
      cv_original_filename: validated && validated.filename,
      cv_content_type: validated && validated.content_type,
      cv_byte_size: validated && byte_size(validated.binary),
      consent_at: Attendance.utc_now(),
      consent_text_version: @consent_text_version,
      consent_source: opts[:consent_source],
      consent_by_id: opts[:consent_by_id],
      created_by_id: opts[:created_by_id]
    }

    %{changeset | data: application}
    |> Repo.insert()
  end

  defp insert_stage_history!(application, from_stage, to_stage, actor, note) do
    {:ok, _history} =
      %StageHistory{}
      |> StageHistory.changeset(%{
        application_id: application.id,
        from_stage: from_stage,
        to_stage: to_stage,
        actor_id: actor && actor.id,
        note: note
      })
      |> Repo.insert()

    :ok
  end

  defp enqueue_applicant_email!(application, applicant) do
    {:ok, delivery} =
      %ApplicantEmailDelivery{}
      |> ApplicantEmailDelivery.changeset(%{
        application_id: application.id,
        email: applicant.email,
        status: "menunggu"
      })
      |> Repo.insert()

    {:ok, _job} = delivery.id |> ApplicantEmail.new_job() |> Oban.insert()
    :ok
  end

  @doc "Pagar produksi: unggahan CV diblokir bila storage belum S3."
  def storage_blocked?, do: Storage.production_warning?()

  defp next_id(table) do
    %{rows: [[id]]} =
      Repo.query!("SELECT nextval(pg_get_serial_sequence($1, 'id'))", [table])

    id
  end

  ## Baca lamaran

  @doc """
  Lamaran satu lowongan. Filter: `:stage`, `:source`, `:search`
  (nama/email). Terurut terbaru.
  """
  def list_applications(opening_id, opts \\ []) do
    Application
    |> where([a], a.job_opening_id == ^opening_id)
    |> filter_application_stage(opts[:stage])
    |> filter_application_source(opts[:source])
    |> filter_application_search(opts[:search])
    |> order_by([a], desc: a.inserted_at, desc: a.id)
    |> preload([:applicant, :job_opening, :tests, :interviews])
    |> Repo.all()
  end

  defp filter_application_stage(query, stage)
       when stage in ~w(lamar screening interview tes offer diterima ditolak),
       do: where(query, [a], a.stage == ^stage)

  defp filter_application_stage(query, _stage), do: query

  defp filter_application_source(query, source)
       when source in ~w(halaman_publik referensi_karyawan walk_in portal_lowongan media_sosial lainnya),
       do: where(query, [a], a.source == ^source)

  defp filter_application_source(query, _source), do: query

  defp filter_application_search(query, search) when is_binary(search) and search != "" do
    pattern = "%" <> String.replace(search, ["%", "_"], "") <> "%"

    from a in query,
      join: ap in Applicant,
      on: ap.id == a.applicant_id,
      where: ilike(ap.name, ^pattern) or ilike(ap.email, ^pattern)
  end

  defp filter_application_search(query, _search), do: query

  @doc """
  Detail lamaran lengkap. Untuk yang bukan `recruitment.manage`,
  kolom nominal offer tidak ikut di-select dari database (bukan
  sekadar disembunyikan di template), jadi view/interviewer tidak
  pernah menerima nominalnya.
  """
  def get_application(id, actor \\ nil) do
    case parse_id(id) do
      nil ->
        nil

      int ->
        case Repo.get(Application, int) do
          nil ->
            nil

          application ->
            preload_application(application, include_offer_salary: can_manage?(actor))
        end
    end
  end

  defp preload_application(application, opts \\ [])

  defp preload_application(nil, _opts), do: nil

  defp preload_application(application, opts) do
    offers_preload =
      if Keyword.get(opts, :include_offer_salary, true) do
        [:department, :position, :supervisor]
      else
        # Select semua kolom offer kecuali offered_salary.
        fields = JobOffer.__schema__(:fields) -- [:offered_salary]
        query = from o in JobOffer, select: struct(o, ^fields)
        {query, [:department, :position, :supervisor]}
      end

    Repo.preload(application, [
      :applicant,
      :converted_employee,
      job_opening: [:department, :position],
      stage_history: [:actor],
      interviews: [:interviewer],
      tests: [:recorded_by],
      offers: offers_preload
    ])
  end

  @doc "Lamaran lain pelamar yang sama (riwayat, termasuk ditolak)."
  def other_applications(%Application{} = application) do
    Repo.all(
      from a in Application,
        where: a.applicant_id == ^application.applicant_id and a.id != ^application.id,
        order_by: [desc: a.inserted_at, desc: a.id],
        preload: [:job_opening]
    )
  end

  @doc "Pengguna aktif untuk pilihan interviewer."
  def interviewer_options do
    Repo.all(
      from u in User,
        where: u.status == "aktif",
        order_by: [asc: u.email],
        select: {u.email, u.id}
    )
  end

  ## Pipeline

  @doc """
  Pindah tahap: maju satu tahap, atau mundur satu tahap wajib
  catatan. Lompat tahap, ke diterima/ditolak lewat fungsi ini, dan
  lowongan selesai ditolak server.
  """
  def move_stage(actor, %Application{} = application, to_stage, note \\ nil) do
    note = trim_or_nil(note)
    pipeline = Application.pipeline()
    from_index = Enum.find_index(pipeline, &(&1 == application.stage))
    to_index = Enum.find_index(pipeline, &(&1 == to_stage))

    with :ok <- ensure_manage(actor),
         :ok <- ensure_application_open(application) do
      cond do
        is_nil(from_index) or is_nil(to_index) ->
          {:error, :invalid_stage_transition}

        to_stage == "diterima" ->
          {:error, :accepted_via_offer}

        to_index == from_index + 1 ->
          change_stage(actor, application, to_stage, note)

        to_index == from_index - 1 and not is_nil(note) ->
          change_stage(actor, application, to_stage, note)

        to_index == from_index - 1 ->
          {:error, :note_required}

        true ->
          {:error, :invalid_stage_transition}
      end
    end
  end

  @doc "Tolak lamaran dari tahap mana pun kecuali diterima terkonversi; kategori wajib."
  def reject_application(actor, %Application{} = application, category, note \\ nil) do
    note = trim_or_nil(note)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_application_open(application) do
      cond do
        application.stage == "ditolak" ->
          {:error, :already_rejected}

        not is_nil(application.converted_employee_id) ->
          {:error, :already_converted}

        category not in Application.rejection_categories() ->
          {:error, :rejection_category_required}

        category == "lainnya" and is_nil(note) ->
          {:error, :note_required}

        true ->
          Notifications.transact(fn ->
            updated =
              application
              |> Ecto.Changeset.change(%{
                stage: "ditolak",
                rejection_category: category,
                rejection_note: note
              })
              |> Repo.update!()

            insert_stage_history!(updated, application.stage, "ditolak", actor, note)
            notify_stage_changed(updated, actor)
            {:ok, preload_application(updated)}
          end)
      end
    end
  end

  @doc "Hidupkan kembali lamaran ditolak ke tahap terakhir sebelum ditolak, beralasan."
  def revive_application(actor, %Application{} = application, note) do
    note = trim_or_nil(note)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_application_open(application) do
      cond do
        application.stage != "ditolak" ->
          {:error, :not_rejected}

        is_nil(note) ->
          {:error, :note_required}

        true ->
          previous =
            Repo.one(
              from h in StageHistory,
                where: h.application_id == ^application.id and h.to_stage == "ditolak",
                order_by: [desc: h.inserted_at, desc: h.id],
                limit: 1,
                select: h.from_stage
            ) || "lamar"

          # Lamaran aktif lain untuk lowongan yang sama menghalangi
          # hidup kembali (partial unique index juga menegakkan).
          active_exists =
            Repo.exists?(
              from a in Application,
                where:
                  a.applicant_id == ^application.applicant_id and
                    a.job_opening_id == ^application.job_opening_id and
                    a.id != ^application.id and a.stage != "ditolak"
            )

          if active_exists do
            {:error, :duplicate_application}
          else
            Notifications.transact(fn ->
              updated =
                application
                |> Ecto.Changeset.change(%{
                  stage: previous,
                  rejection_category: nil,
                  rejection_note: nil
                })
                |> Repo.update!()

              insert_stage_history!(updated, "ditolak", previous, actor, note)
              notify_stage_changed(updated, actor)
              {:ok, preload_application(updated)}
            end)
          end
      end
    end
  end

  defp change_stage(actor, application, to_stage, note) do
    Notifications.transact(fn ->
      updated =
        application
        |> Ecto.Changeset.change(%{stage: to_stage})
        |> Repo.update!()

      insert_stage_history!(updated, application.stage, to_stage, actor, note)
      notify_stage_changed(updated, actor)
      {:ok, preload_application(updated)}
    end)
  end

  defp ensure_application_open(%Application{} = application) do
    opening = Repo.get(JobOpening, application.job_opening_id)

    cond do
      is_nil(opening) -> {:error, :opening_not_found}
      opening.status == "selesai" -> {:error, :opening_finished}
      true -> :ok
    end
  end

  ## Interview

  @doc "Jadwalkan interview (satu baris per interviewer). Hanya manage."
  def schedule_interview(actor, %Application{} = application, attrs) do
    attrs = stringify_keys(attrs)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_application_open(application),
         {:ok, scheduled_at} <- parse_jakarta_datetime(attrs["scheduled_at"]) do
      changeset =
        Interview.changeset(
          %Interview{application_id: application.id, created_by_id: actor.id},
          %{
            "interviewer_id" => attrs["interviewer_id"],
            "scheduled_at" => scheduled_at,
            "place" => attrs["place"]
          }
        )

      if changeset.valid? and
           active_user?(changeset.changes[:interviewer_id] || attrs["interviewer_id"]) do
        Notifications.transact(fn ->
          case Repo.insert(changeset) do
            {:ok, interview} ->
              notify_interview_scheduled(application, interview, actor, "dijadwalkan")

              {:ok,
               Repo.preload(interview, [:interviewer, application: [:applicant, :job_opening]])}

            {:error, changeset} ->
              {:error, changeset}
          end
        end)
      else
        if changeset.valid? do
          {:error, :interviewer_not_active}
        else
          {:error, changeset}
        end
      end
    end
  end

  @doc "Ubah jadwal/tempat interview terjadwal (manage); interviewer dikabari."
  def reschedule_interview(actor, %Interview{} = interview, attrs) do
    attrs = stringify_keys(attrs)

    with :ok <- ensure_manage(actor),
         :ok <- ensure_interview_scheduled(interview),
         {:ok, scheduled_at} <- parse_jakarta_datetime(attrs["scheduled_at"]) do
      Notifications.transact(fn ->
        updated =
          interview
          |> Ecto.Changeset.change(%{
            scheduled_at: scheduled_at,
            place: trim_or_nil(attrs["place"])
          })
          |> Repo.update!()

        application = Repo.get!(Application, interview.application_id)
        notify_interview_scheduled(application, updated, actor, "diubah jadwalnya")
        {:ok, Repo.preload(updated, [:interviewer])}
      end)
    end
  end

  def cancel_interview(actor, %Interview{} = interview) do
    with :ok <- ensure_manage(actor),
         :ok <- ensure_interview_scheduled(interview) do
      Notifications.transact(fn ->
        updated =
          interview
          |> Ecto.Changeset.change(%{status: "batal"})
          |> Repo.update!()

        application = Repo.get!(Application, interview.application_id)
        notify_interview_scheduled(application, updated, actor, "dibatalkan")
        {:ok, Repo.preload(updated, [:interviewer])}
      end)
    end
  end

  defp ensure_interview_scheduled(%Interview{status: "terjadwal"}), do: :ok
  defp ensure_interview_scheduled(_interview), do: {:error, :interview_not_scheduled}

  @doc """
  Isi catatan + rekomendasi interview: hanya interviewer
  bersangkutan atau recruitment.manage, dan hanya sekali (koreksi
  lewat interview/catatan baru, catatan orang lain tidak diubah).
  """
  def submit_interview_note(actor, %Interview{} = interview, attrs) do
    cond do
      not (can_manage?(actor) or
               (match?(%User{status: "aktif"}, actor) and actor.id == interview.interviewer_id)) ->
        {:error, :unauthorized}

      interview.status == "batal" ->
        {:error, :interview_cancelled}

      not is_nil(interview.submitted_at) ->
        {:error, :note_already_submitted}

      true ->
        changeset = Interview.note_changeset(interview, stringify_keys(attrs))

        if changeset.valid? do
          Notifications.transact(fn ->
            updated =
              changeset
              |> Ecto.Changeset.put_change(:status, "selesai")
              |> Ecto.Changeset.put_change(:submitted_at, Attendance.utc_now())
              |> Repo.update!()

            application = Repo.get!(Application, interview.application_id)
            notify_interview_note(application, updated, actor)
            {:ok, Repo.preload(updated, [:interviewer])}
          end)
        else
          {:error, changeset}
        end
    end
  end

  @doc "Interview yang ditugaskan ke user (halaman Interview Saya)."
  def list_my_interviews(%User{id: user_id}), do: list_my_interviews(user_id)

  def list_my_interviews(user_id) when is_integer(user_id) do
    Repo.all(
      from i in Interview,
        where: i.interviewer_id == ^user_id,
        order_by: [asc: i.scheduled_at, asc: i.id],
        preload: [application: [:applicant, :job_opening]]
    )
  end

  def get_interview(id) do
    case parse_id(id) do
      nil -> nil
      int -> Interview |> Repo.get(int) |> preload_interview()
    end
  end

  defp preload_interview(nil), do: nil

  defp preload_interview(interview),
    do: Repo.preload(interview, [:interviewer, application: [:applicant, :job_opening]])

  defp active_user?(user_id) do
    case parse_id(user_id) do
      nil -> false
      int -> Repo.exists?(from u in User, where: u.id == ^int and u.status == "aktif")
    end
  end

  # Input datetime-local form = waktu dinding Jakarta -> UTC.
  defp parse_jakarta_datetime(value) when is_binary(value) do
    value = String.trim(value)
    # datetime-local browser mengirim "2026-12-23T10:00" tanpa detik.
    value = if String.length(value) == 16, do: value <> ":00", else: value

    with {:ok, naive} <- NaiveDateTime.from_iso8601(value) do
      {:ok, Attendance.jakarta_to_utc(naive)}
    else
      _ -> {:error, :invalid_schedule}
    end
  end

  defp parse_jakarta_datetime(%DateTime{} = datetime), do: {:ok, datetime}
  defp parse_jakarta_datetime(_value), do: {:error, :invalid_schedule}

  ## Tes

  @doc "Catat hasil tes (skor 0-100 dan/atau catatan). Hanya manage, tahap tes."
  def record_test(actor, %Application{} = application, attrs) do
    with :ok <- ensure_manage(actor),
         :ok <- ensure_application_open(application) do
      if application.stage != "tes" do
        {:error, :not_in_test_stage}
      else
        %ApplicationTest{application_id: application.id, recorded_by_id: actor.id}
        |> ApplicationTest.changeset(stringify_keys(attrs))
        |> Repo.insert()
      end
    end
  end

  ## Offer

  @doc """
  Buat offer pada tahap offer; offer diajukan sebelumnya menjadi
  digantikan dalam transaksi yang sama.
  """
  def create_offer(actor, %Application{} = application, attrs) do
    with :ok <- ensure_manage(actor),
         :ok <- ensure_application_open(application) do
      if application.stage != "offer" do
        {:error, :not_in_offer_stage}
      else
        changeset =
          JobOffer.changeset(
            %JobOffer{application_id: application.id, created_by_id: actor.id},
            stringify_keys(attrs)
          )

        if changeset.valid? do
          Notifications.transact(fn ->
            Repo.update_all(
              from(o in JobOffer,
                where: o.application_id == ^application.id and o.status == "diajukan"
              ),
              set: [status: "digantikan", updated_at: Attendance.utc_now()]
            )

            case Repo.insert(changeset) do
              {:ok, offer} -> {:ok, Repo.preload(offer, [:department, :position, :supervisor])}
              {:error, changeset} -> {:error, changeset}
            end
          end)
        else
          {:error, changeset}
        end
      end
    end
  end

  @doc """
  Tandai offer diterima/ditolak. Diterima memindahkan lamaran ke
  diterima satu transaksi + riwayat tahap.
  """
  def decide_offer(actor, %JobOffer{} = offer, decision)
      when decision in ["diterima", "ditolak"] do
    with :ok <- ensure_manage(actor) do
      application = Repo.get!(Application, offer.application_id)

      cond do
        offer.status != "diajukan" ->
          {:error, :offer_not_pending}

        true ->
          case ensure_application_open(application) do
            :ok ->
              Notifications.transact(fn ->
                updated_offer =
                  offer
                  |> Ecto.Changeset.change(%{
                    status: decision,
                    decided_at: Attendance.utc_now()
                  })
                  |> Repo.update!()

                updated_application =
                  if decision == "diterima" do
                    updated =
                      application
                      |> Ecto.Changeset.change(%{stage: "diterima"})
                      |> Repo.update!()

                    insert_stage_history!(
                      updated,
                      application.stage,
                      "diterima",
                      actor,
                      "Offer diterima"
                    )

                    updated
                  else
                    application
                  end

                notify_offer_decided(updated_application, updated_offer, actor)
                {:ok, preload_application(updated_application)}
              end)

            error ->
              error
          end
      end
    end
  end

  def decide_offer(_actor, _offer, _decision), do: {:error, :invalid_decision}

  @doc "Offer diajukan yang lewat masa berlaku -> kedaluwarsa (worker harian)."
  def expire_offers(today \\ Attendance.jakarta_today()) do
    offers =
      Repo.all(
        from o in JobOffer,
          where: o.status == "diajukan" and not is_nil(o.valid_until) and o.valid_until < ^today,
          preload: [application: [:applicant, :job_opening]]
      )

    Enum.count(offers, fn offer ->
      Notifications.transact(fn ->
        updated =
          offer
          |> Ecto.Changeset.change(%{status: "kedaluwarsa", decided_at: Attendance.utc_now()})
          |> Repo.update!()

        notify_offer_decided(offer.application, updated, nil)
        {:ok, updated}
      end)

      true
    end)
  end

  @doc "Status offer tampil: kedaluwarsa dihitung saat dibaca juga."
  def offer_display_status(
        %JobOffer{status: "diajukan", valid_until: %Date{} = valid_until},
        today
      ) do
    if Date.compare(valid_until, today) == :lt, do: "kedaluwarsa", else: "diajukan"
  end

  def offer_display_status(%JobOffer{status: status}, _today), do: status

  ## Konversi jadi karyawan

  @doc """
  Konversi lamaran diterima jadi karyawan satu transaksi: karyawan
  + CV disalin ke kunci dokumen karyawan baru (jenis lainnya
  "CV lamaran") + tautan balik. Hanya sekali. Nominal offer tidak
  menjadi konfigurasi gaji. Akun pengguna tidak dibuat otomatis.

  Sprint 17 (FR-15, OI-40): dalam transaksi yang sama onboarding
  dimulai otomatis dari template bawaan (`start_on = hire_date`),
  kecuali `attrs["start_onboarding"]` dimatikan ("false"/false).
  Template kosong/gagal tidak menggagalkan konversi — dicatat log
  + kabar ke HR, onboarding bisa dimulai manual menyusul. Hasil
  memuat `:onboarding` (atau nil).
  """
  def convert_to_employee(actor, %Application{} = application, attrs) do
    attrs = stringify_keys(attrs)
    application = preload_application(application)
    offer = Enum.find(application.offers, &(&1.status == "diterima"))

    with :ok <- ensure_manage(actor),
         :ok <- ensure_application_open(application) do
      cond do
        application.stage != "diterima" or is_nil(offer) ->
          {:error, :not_accepted}

        not is_nil(application.converted_employee_id) ->
          {:error, :already_converted}

        true ->
          do_convert(actor, application, offer, attrs)
      end
    end
  end

  defp do_convert(actor, application, offer, attrs) do
    hire_date = parse_date_or(attrs["hire_date"], offer.start_on || Attendance.jakarta_today())
    status = attrs["status"] || offer.employment_status

    employee_attrs = %{
      "name" => application.applicant.name,
      "employee_code" => attrs["employee_code"],
      "status" => status,
      "hire_date" => hire_date,
      "department_id" => attrs["department_id"] || offer.department_id,
      "position_id" => attrs["position_id"] || offer.position_id,
      "supervisor_id" => attrs["supervisor_id"] || offer.supervisor_id,
      "probation_until" => probation_until(attrs, status, hire_date),
      "contract_until" => contract_until(attrs, status, hire_date)
    }

    employee_changeset = Employee.changeset(%Employee{}, employee_attrs)

    if employee_changeset.valid? do
      # Salin CV ke kunci dokumen karyawan lebih dulu; transaksi
      # gagal -> salinan yatim dihapus.
      copy = copy_cv_for_employee(application)

      case copy do
        {:ok, copied} ->
          result =
            Notifications.transact(fn ->
              with {:ok, employee} <- Repo.insert(employee_changeset),
                   {:ok, _document} <- insert_cv_document(actor, employee, application, copied),
                   {:ok, updated} <-
                     application
                     |> Ecto.Changeset.change(%{
                       converted_employee_id: employee.id,
                       converted_at: Attendance.utc_now()
                     })
                     |> Repo.update() do
                insert_stage_history!(
                  updated,
                  "diterima",
                  "diterima",
                  actor,
                  conversion_note(employee, offer, employee_attrs)
                )

                onboarding =
                  if start_onboarding?(attrs) do
                    {:ok, onboarding} =
                      Hris.Onboarding.start_from_recruitment(actor, employee)

                    onboarding
                  end

                notify_converted(updated, employee, actor)

                {:ok,
                 %{
                   application: preload_application(updated),
                   employee: employee,
                   onboarding: onboarding
                 }}
              end
            end)

          case result do
            {:ok, _} = ok ->
              ok

            {:error, reason} ->
              if copied, do: Storage.delete(copied.storage_key)
              {:error, reason}
          end

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:error, employee_changeset}
    end
  end

  # Checkbox "Mulai onboarding" form konversi tercentang default;
  # hanya nilai eksplisit mati yang melewatkan pemicu otomatis.
  defp start_onboarding?(attrs) do
    attrs["start_onboarding"] not in [false, "false", "0", "off"]
  end

  # Riwayat konversi mencatat selisih dari offer yang diterima
  # (departemen/jabatan/status/atasan/tanggal masuk), bukan hanya
  # kode karyawan.
  defp conversion_note(employee, offer, employee_attrs) do
    changes =
      [
        {"status", offer.employment_status, employee_attrs["status"]},
        {"departemen", offer.department_id, employee_attrs["department_id"]},
        {"jabatan", offer.position_id, employee_attrs["position_id"]},
        {"atasan", offer.supervisor_id, employee_attrs["supervisor_id"]},
        {"tanggal masuk", offer.start_on, employee_attrs["hire_date"]}
      ]
      |> Enum.filter(fn {_label, from, to} -> to_string(from || "") != to_string(to || "") end)
      |> Enum.map_join(", ", fn {label, from, to} ->
        "#{label}: #{from || "-"} -> #{to || "-"}"
      end)

    base = "Dikonversi jadi karyawan #{employee.employee_code}"
    if changes == "", do: base, else: base <> "; berubah dari offer: " <> changes
  end

  defp probation_until(attrs, "tetap", hire_date) do
    case Map.fetch(attrs, "probation_until") do
      {:ok, value} -> parse_date_or(value, nil)
      :error -> hire_date && shift_months(hire_date, 3)
    end
  end

  defp probation_until(_attrs, _status, _hire_date), do: nil

  defp contract_until(attrs, "kontrak", hire_date) do
    case Map.fetch(attrs, "contract_until") do
      {:ok, value} -> parse_date_or(value, nil)
      :error -> hire_date && shift_months(hire_date, 12)
    end
  end

  defp contract_until(_attrs, _status, _hire_date), do: nil

  # Geser tanggal sejumlah bulan kalender (probation +3 bulan,
  # kontrak +1 tahun), hari dijepit ke akhir bulan tujuan.
  defp shift_months(%Date{} = date, months) do
    total = date.year * 12 + (date.month - 1) + months
    year = div(total, 12)
    month = rem(total, 12) + 1
    day = min(date.day, Date.days_in_month(Date.new!(year, month, 1)))
    Date.new!(year, month, day)
  end

  defp copy_cv_for_employee(%Application{cv_storage_key: nil}), do: {:ok, nil}

  defp copy_cv_for_employee(%Application{} = application) do
    case Storage.fetch(application.cv_storage_key) do
      {:ok, binary, _content_type} ->
        ext =
          application.cv_original_filename
          |> Path.extname()
          |> String.trim_leading(".")
          |> String.downcase()

        unique = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
        # employee_id belum diketahui sebelum insert; kunci memakai
        # application id sebagai segmen seri dokumen hasil konversi.
        storage_key = "employee-documents/from-recruitment/#{application.id}/#{unique}.#{ext}"

        case Storage.put(storage_key, binary, application.cv_content_type) do
          :ok ->
            {:ok,
             %{
               storage_key: storage_key,
               filename: application.cv_original_filename,
               content_type: application.cv_content_type,
               byte_size: byte_size(binary)
             }}

          {:error, reason} ->
            {:error, {:storage_failed, reason}}
        end

      {:error, reason} ->
        {:error, {:storage_failed, reason}}
    end
  end

  defp insert_cv_document(_actor, _employee, _application, nil), do: {:ok, nil}

  defp insert_cv_document(actor, employee, _application, copied) do
    id = next_id("employee_documents")

    %EmployeeDocument{
      id: id,
      series_id: id,
      employee_id: employee.id,
      version: 1,
      is_current: true,
      original_filename: copied.filename,
      storage_key: copied.storage_key,
      content_type: copied.content_type,
      byte_size: copied.byte_size,
      uploaded_by_id: actor.id
    }
    |> EmployeeDocument.changeset(%{"kind" => "lainnya", "title" => "CV lamaran"})
    |> Repo.insert()
  end

  ## Retensi pelamar (OI-28)

  @doc """
  Hapus pelamar manual beralasan: identitas + kontak + CV + catatan
  interview dihapus, tombstone + audit dipertahankan, lamaran/
  riwayat anonim untuk statistik. Terkonversi tidak bisa dihapus
  dari rekrutmen.
  """
  def delete_applicant(actor, %Applicant{} = applicant, reason) do
    reason = trim_or_nil(reason)

    with :ok <- ensure_manage(actor) do
      cond do
        not is_nil(applicant.deleted_at) ->
          {:error, :already_deleted}

        is_nil(reason) ->
          {:error, :delete_reason_required}

        Repo.exists?(
          from a in Application,
            where: a.applicant_id == ^applicant.id and not is_nil(a.converted_employee_id)
        ) ->
          {:error, :applicant_converted}

        true ->
          applications =
            Repo.all(from a in Application, where: a.applicant_id == ^applicant.id)

          cv_keys = applications |> Enum.map(& &1.cv_storage_key) |> Enum.reject(&is_nil/1)

          result =
            Repo.transaction(fn ->
              # Catatan interview + surat lamaran + kontak dihapus.
              application_ids = Enum.map(applications, & &1.id)

              Repo.update_all(
                from(i in Interview, where: i.application_id in ^application_ids),
                set: [note: nil, recommendation: nil, updated_at: Attendance.utc_now()]
              )

              Repo.update_all(
                from(a in Application, where: a.id in ^application_ids),
                set: [
                  cover_note: nil,
                  cv_storage_key: nil,
                  cv_original_filename: nil,
                  cv_content_type: nil,
                  cv_byte_size: nil,
                  updated_at: Attendance.utc_now()
                ]
              )

              deleted =
                applicant
                |> Ecto.Changeset.change(%{
                  name: "[Pelamar dihapus]",
                  email: deleted_email(applicant),
                  phone: nil,
                  note: nil,
                  deleted_at: Attendance.utc_now(),
                  deleted_by_id: actor.id,
                  delete_reason: reason
                })
                |> Repo.update!()

              {:ok, _log} =
                %AccessLog{}
                |> AccessLog.changeset(%{
                  actor_id: actor.id,
                  applicant_id: applicant.id,
                  applicant_name: applicant.name,
                  action: "hapus_pelamar",
                  reason: reason
                })
                |> Repo.insert()

              deleted
            end)

          case result do
            {:ok, deleted} ->
              Enum.each(cv_keys, fn key ->
                case Storage.delete(key) do
                  :ok ->
                    :ok

                  {:error, storage_reason} ->
                    Logger.warning(
                      "CV pelamar gagal dihapus dari storage (applicant_id=#{applicant.id}): " <>
                        inspect(storage_reason)
                    )
                end
              end)

              {:ok, deleted}

            {:error, reason} ->
              {:error, reason}
          end
      end
    end
  end

  def get_applicant(id) do
    case parse_id(id) do
      nil -> nil
      int -> Repo.get(Applicant, int)
    end
  end

  ## Akses CV

  @doc """
  Boleh lihat CV: recruitment.view/manage, atau interviewer yang
  ditugaskan pada lamaran itu (akun aktif). Selain itu tidak.
  """
  def can_view_cv?(actor, %Application{} = application) do
    cond do
      is_nil(application.cv_storage_key) ->
        false

      can_view?(actor) ->
        true

      match?(%User{status: "aktif"}, actor) ->
        Repo.exists?(
          from i in Interview,
            where: i.application_id == ^application.id and i.interviewer_id == ^actor.id
        )

      true ->
        false
    end
  end

  def can_view_cv?(_actor, _application), do: false

  @doc "Audit akses CV sebelum byte dikirim; gagal = berkas tidak dikirim."
  def record_cv_access(actor, %Application{} = application, action)
      when action in ["lihat_cv", "unduh_cv"] do
    application = preload_application(application)

    %AccessLog{}
    |> AccessLog.changeset(%{
      actor_id: actor && actor.id,
      application_id: application.id,
      applicant_id: application.applicant_id,
      applicant_name: application.applicant && application.applicant.name,
      job_title: application.job_opening && application.job_opening.title,
      action: action
    })
    |> Repo.insert()
  end

  def list_access_logs(limit \\ 100) do
    Repo.all(
      from log in AccessLog,
        order_by: [desc: log.inserted_at, desc: log.id],
        limit: ^limit,
        preload: [:actor]
    )
  end

  ## Panel dashboard & laporan

  @doc "Angka panel rekrutmen dashboard HR (gate recruitment.view di UI)."
  def dashboard_panel(today \\ Attendance.jakarta_today()) do
    stale_cutoff = DateTime.add(Attendance.utc_now(), -7 * 86_400, :second)
    now = Attendance.utc_now()

    %{
      open_openings:
        Repo.aggregate(
          from(o in JobOpening,
            where:
              o.status == "dibuka" and (is_nil(o.opens_on) or o.opens_on <= ^today) and
                (is_nil(o.closes_on) or o.closes_on >= ^today)
          ),
          :count
        ),
      stale_lamar:
        Repo.aggregate(
          from(a in Application, where: a.stage == "lamar" and a.inserted_at < ^stale_cutoff),
          :count
        ),
      overdue_interviews:
        Repo.aggregate(
          from(i in Interview,
            where: i.status == "terjadwal" and i.scheduled_at < ^now and is_nil(i.submitted_at)
          ),
          :count
        ),
      expired_offers:
        Repo.aggregate(
          from(o in JobOffer,
            where: o.status == "diajukan" and not is_nil(o.valid_until) and o.valid_until < ^today
          ),
          :count
        )
    }
  end

  @doc """
  Baris laporan rekrutmen: lamaran dalam rentang tanggal lamar
  (Jakarta) + filter lowongan/departemen/tahap/sumber. Tanpa
  kontak, nominal, catatan interview (ditegakkan dataset laporan).
  """
  def report_applications(opts) do
    date_from = Keyword.fetch!(opts, :date_from)
    date_to = Keyword.fetch!(opts, :date_to)
    from_utc = date_from |> NaiveDateTime.new!(~T[00:00:00]) |> Attendance.jakarta_to_utc()

    to_utc =
      date_to |> Date.add(1) |> NaiveDateTime.new!(~T[00:00:00]) |> Attendance.jakarta_to_utc()

    Application
    |> where([a], a.inserted_at >= ^from_utc and a.inserted_at < ^to_utc)
    |> filter_report_opening(opts[:job_opening_id])
    |> filter_report_department(opts[:department_id])
    |> filter_application_stage(opts[:stage])
    |> filter_application_source(opts[:source])
    |> order_by([a], asc: a.inserted_at, asc: a.id)
    |> limit(50_001)
    |> preload([
      :applicant,
      :stage_history,
      :tests,
      :interviews,
      :offers,
      :converted_employee,
      job_opening: [:department, :position]
    ])
    |> Repo.all()
  end

  defp filter_report_opening(query, opening_id) when is_integer(opening_id),
    do: where(query, [a], a.job_opening_id == ^opening_id)

  defp filter_report_opening(query, _opening_id), do: query

  defp filter_report_department(query, department_id) when is_integer(department_id) do
    from a in query,
      join: o in JobOpening,
      on: o.id == a.job_opening_id,
      where: o.department_id == ^department_id
  end

  defp filter_report_department(query, _department_id), do: query

  ## Notifikasi rekrutmen (kategori rekrutmen, tanpa isi sensitif)

  # Email tombstone: hash email asli (tidak bisa dibalik ke alamat
  # asal), alamat asal bebas dipakai melamar lagi sebagai pelamar
  # baru.
  defp deleted_email(applicant) do
    hash =
      :crypto.hash(:sha256, applicant.email)
      |> Base.encode16(case: :lower)
      |> binary_part(0, 32)

    "dihapus-#{hash}@dihapus.invalid"
  end

  defp notify_application_created(application, opening, applicant, actor) do
    notify_permission_holders(
      "recruitment.view",
      %{
        event_type: "recruitment_application_created",
        category: "rekrutmen",
        title: "Pelamar baru",
        body: "Pelamar baru: #{applicant.name} — #{opening.title}.",
        path: "/hr/rekrutmen/lamaran/#{application.id}",
        entity_type: "application",
        entity_id: application.id,
        dedupe_key: "recruitment_application_created:#{application.id}"
      },
      actor
    )
  end

  defp notify_stage_changed(application, actor) do
    application = preload_application(application)

    notify_permission_holders(
      "recruitment.view",
      %{
        event_type: "recruitment_stage_changed",
        category: "rekrutmen",
        title: "Lamaran pindah tahap",
        body:
          "Lamaran #{application.applicant.name} — #{application.job_opening.title} " <>
            "sekarang tahap #{stage_label(application.stage)}.",
        path: "/hr/rekrutmen/lamaran/#{application.id}",
        entity_type: "application",
        entity_id: application.id,
        dedupe_key:
          "recruitment_stage_changed:#{application.id}:#{application.stage}:" <>
            "#{DateTime.to_unix(Attendance.utc_now())}:#{System.unique_integer([:positive])}"
      },
      actor
    )
  end

  defp notify_interview_scheduled(application, interview, actor, verb) do
    # Pelaku yang menjadwalkan dirinya sendiri tidak dinotifikasi.
    if actor && actor.id == interview.interviewer_id do
      {:ok, :skipped_actor}
    else
      do_notify_interview_scheduled(application, interview, verb)
    end
  end

  defp do_notify_interview_scheduled(application, interview, verb) do
    application = preload_application(application)
    when_text = Attendance.format_jakarta_datetime(interview.scheduled_at)

    Notifications.notify([interview.interviewer_id], %{
      event_type: "recruitment_interview_scheduled",
      category: "rekrutmen",
      title: "Interview #{verb}",
      body:
        "Interview #{application.applicant.name} — #{application.job_opening.title} " <>
          "#{verb} pada #{when_text} WIB.",
      path: "/interview-saya",
      entity_type: "interview",
      entity_id: interview.id,
      dedupe_key:
        "recruitment_interview_scheduled:#{interview.id}:#{verb}:" <>
          "#{DateTime.to_unix(Attendance.utc_now())}:#{System.unique_integer([:positive])}"
    })
  end

  defp notify_interview_note(application, interview, actor) do
    application = preload_application(application)

    notify_permission_holders(
      "recruitment.view",
      %{
        event_type: "recruitment_interview_note",
        category: "rekrutmen",
        title: "Catatan interview terkirim",
        body:
          "Catatan interview #{application.applicant.name} — " <>
            "#{application.job_opening.title} sudah terkirim.",
        path: "/hr/rekrutmen/lamaran/#{application.id}",
        entity_type: "interview",
        entity_id: interview.id,
        dedupe_key: "recruitment_interview_note:#{interview.id}"
      },
      actor
    )
  end

  defp notify_offer_decided(application, offer, actor) do
    application = preload_application(application)

    notify_permission_holders(
      "recruitment.manage",
      %{
        event_type: "recruitment_offer_decided",
        category: "rekrutmen",
        title: "Offer #{JobOffer.status_label(offer.status)}",
        body:
          "Offer untuk #{application.applicant.name} — " <>
            "#{application.job_opening.title} berstatus " <>
            "#{JobOffer.status_label(offer.status)}.",
        path: "/hr/rekrutmen/lamaran/#{application.id}",
        entity_type: "job_offer",
        entity_id: offer.id,
        dedupe_key: "recruitment_offer_decided:#{offer.id}:#{offer.status}"
      },
      actor
    )
  end

  defp notify_converted(application, employee, actor) do
    application = preload_application(application)

    notify_permission_holders(
      "recruitment.view",
      %{
        event_type: "recruitment_converted",
        category: "rekrutmen",
        title: "Pelamar jadi karyawan",
        body:
          "#{application.applicant.name} dikonversi jadi karyawan " <>
            "#{employee.employee_code}.",
        path: "/hr/karyawan/#{employee.id}",
        entity_type: "application",
        entity_id: application.id,
        dedupe_key: "recruitment_converted:#{application.id}"
      },
      actor
    )
  end

  # Penerima permission selain pelaku; manage juga menerima kabar
  # view (manage mengimplikasikan baca).
  defp notify_permission_holders(permission, attrs, actor) do
    permissions =
      if permission == "recruitment.view" do
        ["recruitment.view", "recruitment.manage"]
      else
        [permission]
      end

    recipient_ids =
      permissions
      |> Enum.flat_map(&Authorization.users_with_permission/1)
      |> Enum.map(& &1.id)
      |> Enum.uniq()
      |> Enum.reject(&(&1 == (actor && actor.id)))

    Notifications.notify(recipient_ids, attrs)
  end

  ## Helper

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

  defp trim_or_nil(nil), do: nil

  defp trim_or_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_or_nil(value), do: value

  defp parse_date_or(%Date{} = date, _default), do: date
  defp parse_date_or(nil, default), do: default
  defp parse_date_or("", default), do: default

  defp parse_date_or(value, default) when is_binary(value) do
    case Date.from_iso8601(String.trim(value)) do
      {:ok, date} -> date
      _ -> default
    end
  end

  defp parse_date_or(_value, default), do: default
end
