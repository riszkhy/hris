defmodule Hris.Documents do
  @moduledoc """
  Dokumen karyawan (FR-11 Sprint 13, disetujui Riszkhy 21 Des 2026).

  Keputusan yang mengikat (spesifikasi Sprint 13):

  - Jenis tetap di kode: KTP, KK, ijazah, kontrak, sertifikat,
    paklaring (Sprint 18 OI-45, tidak terlihat atasan, tidak
    wajib), lainnya. Wajib per status: KTP+KK semua status, ijazah
    Tetap+Kontrak, kontrak wajib Kontrak (OI-18 default disetujui).
  - Upload/ganti/hapus hanya pemegang `documents.manage` (HR saja);
    karyawan melihat dokumennya sendiri tanpa upload mandiri.
  - Akses per dokumen satu fungsi `can_view?/2` (OI-19): pemegang
    `documents.view`/`documents.manage` semua jenis; pemilik
    dokumennya sendiri; atasan langsung hanya kontrak + sertifikat
    bawahannya (`supervisor_visible_kinds/0`, satu-satunya sumber
    kebenaran untuk UI, controller, dan pengingat P4).
  - Berkas di object storage private yang sama dengan selfie/surat
    dokter (`Hris.Attendance.Storage`, IS3 pola `R2_*`), kunci acak,
    tidak pernah ber-URL publik. Format jpg/png/webp/pdf maks 10 MB
    (OI-22), divalidasi server termasuk magic bytes.
  - Upload diblokir di produksi bila storage belum S3
    terkonfigurasi: arsip KTP/KK tidak boleh diam-diam mendarat di
    disk ephemeral. Dev/test adapter lokal tetap jalan.
  - Versi: ganti membuat baris baru satu seri, versi lama tetap
    bisa dibuka pihak berhak. Hapus manual beralasan = tombstone +
    objek storage dihapus; tidak ada hapus otomatis (OI-21).
  - Setiap lihat/unduh/upload/ganti/hapus tercatat audit
    (`document_access_logs`), ditulis sebelum berkas dikirim.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Hris.Accounts.User
  alias Hris.Attendance.Storage
  alias Hris.Authorization
  alias Hris.Documents.{AccessLog, EmployeeDocument}
  alias Hris.Employees.Employee
  alias Hris.Repo

  @kinds EmployeeDocument.kinds()

  @kind_labels %{
    "ktp" => "KTP",
    "kk" => "Kartu Keluarga (KK)",
    "ijazah" => "Ijazah",
    "kontrak" => "Kontrak kerja",
    "sertifikat" => "Sertifikat",
    "paklaring" => "Paklaring / surat keterangan kerja",
    "lainnya" => "Lainnya"
  }

  # OI-19: hanya dua jenis ini yang boleh dilihat atasan langsung.
  @supervisor_visible_kinds ["kontrak", "sertifikat"]

  # OI-18 default disetujui: kewajiban per status karyawan.
  @required_kinds %{
    "tetap" => ["ktp", "kk", "ijazah"],
    "kontrak" => ["ktp", "kk", "ijazah", "kontrak"],
    "harian" => ["ktp", "kk"]
  }

  # OI-22: 10 MB, naik dari pola 5 MB selfie/surat dokter karena
  # pindaian kontrak/ijazah banyak halaman.
  @max_bytes 10 * 1024 * 1024

  @content_types %{
    "image/jpeg" => "jpg",
    "image/png" => "png",
    "image/webp" => "webp",
    "application/pdf" => "pdf"
  }

  @extensions %{
    "jpg" => "image/jpeg",
    "jpeg" => "image/jpeg",
    "png" => "image/png",
    "webp" => "image/webp",
    "pdf" => "application/pdf"
  }

  def kinds, do: @kinds
  def kind_label(kind), do: Map.get(@kind_labels, kind, kind)
  def kind_options, do: Enum.map(@kinds, &{kind_label(&1), &1})
  def supervisor_visible_kinds, do: @supervisor_visible_kinds
  def required_kinds(status), do: Map.get(@required_kinds, status, [])
  def max_bytes, do: @max_bytes
  def allowed_content_types, do: Map.keys(@content_types)

  @doc "Label dokumen untuk UI/notifikasi: jenis + judul bila ada."
  def document_label(%EmployeeDocument{kind: kind, title: title}) do
    if title in [nil, ""] do
      kind_label(kind)
    else
      "#{kind_label(kind)} — #{title}"
    end
  end

  @doc """
  Status kedaluwarsa versi berlaku terhadap `today`:
  `:expired | :expiring (<= 30 hari) | :ok | :none`.
  """
  def expiry_status(%EmployeeDocument{expires_on: nil}, _today), do: :none

  def expiry_status(%EmployeeDocument{expires_on: expires_on}, today) do
    cond do
      Date.compare(expires_on, today) == :lt -> :expired
      Date.diff(expires_on, today) <= 30 -> :expiring
      true -> :ok
    end
  end

  ## Baca

  @doc "Satu dokumen (termasuk terhapus) + karyawan pemilik, atau nil. ID tidak valid = nil."
  def get_document(id) do
    case parse_id(id) do
      nil ->
        nil

      int ->
        EmployeeDocument
        |> Repo.get(int)
        |> preload_document()
    end
  end

  defp preload_document(nil), do: nil
  defp preload_document(document), do: Repo.preload(document, [:employee, :uploaded_by])

  @doc """
  Semua dokumen belum terhapus milik karyawan (semua seri + versi),
  terurut jenis sesuai urutan spec lalu judul/seri/versi terbaru.
  Hanya dipanggil setelah cek akses halaman.
  """
  def list_for_employee(employee_id) do
    Repo.all(
      from d in EmployeeDocument,
        where: d.employee_id == ^employee_id and is_nil(d.deleted_at),
        preload: [:employee, :uploaded_by]
    )
    |> sort_documents()
  end

  @doc """
  Dokumen kontrak + sertifikat bawahan langsung atasan
  `supervisor_employee_id` (semua versi belum terhapus). Query
  sesempit `can_view?/2` — jenis lain tidak pernah diambil.
  """
  def list_for_supervisor(supervisor_employee_id) do
    Repo.all(
      from d in EmployeeDocument,
        join: e in Employee,
        on: e.id == d.employee_id,
        where:
          e.supervisor_id == ^supervisor_employee_id and
            d.kind in ^@supervisor_visible_kinds and is_nil(d.deleted_at),
        order_by: [asc: e.name, asc: d.kind, asc: d.series_id, desc: d.version],
        preload: [:employee, :uploaded_by]
    )
  end

  @doc "Bawahan langsung karyawan `supervisor_employee_id` (untuk pesan kosong UI atasan)."
  def subordinates(supervisor_employee_id) do
    Repo.all(
      from e in Employee,
        where: e.supervisor_id == ^supervisor_employee_id,
        order_by: [asc: e.name]
    )
  end

  @doc """
  Kelompokkan daftar dokumen per seri versi:
  `[%{series_id, kind, current, latest, versions}]`, `versions`
  terbaru dulu, `current` nil bila versi berlaku sudah dihapus
  (versi lama tidak otomatis naik kembali).
  """
  def group_series(documents) do
    documents
    |> Enum.group_by(& &1.series_id)
    |> Enum.map(fn {series_id, versions} ->
      versions = Enum.sort_by(versions, & &1.version, :desc)
      latest = hd(versions)

      %{
        series_id: series_id,
        kind: latest.kind,
        current: Enum.find(versions, & &1.is_current),
        latest: latest,
        versions: versions
      }
    end)
    |> Enum.sort_by(fn group ->
      {kind_index(group.kind), String.downcase(group.latest.title || ""), group.series_id}
    end)
  end

  defp sort_documents(documents) do
    Enum.sort_by(documents, fn d ->
      {kind_index(d.kind), String.downcase(d.title || ""), d.series_id, -d.version}
    end)
  end

  defp kind_index(kind), do: Enum.find_index(@kinds, &(&1 == kind)) || length(@kinds)

  @doc """
  Kelengkapan dokumen wajib karyawan:
  `%{required: [...], fulfilled: [...], missing: [...]}` (kode jenis).
  Terpenuhi = ada versi berlaku belum terhapus jenis itu; dokumen
  berlaku yang sudah lewat kedaluwarsa tetap terhitung ada
  (kelengkapan dan kedaluwarsa dua sinyal berbeda).
  """
  def completeness(%Employee{} = employee) do
    required = required_kinds(employee.status)

    fulfilled_kinds =
      MapSet.new(
        Repo.all(
          from d in EmployeeDocument,
            where:
              d.employee_id == ^employee.id and d.is_current == true and
                is_nil(d.deleted_at),
            select: d.kind,
            distinct: true
        )
      )

    %{
      required: required,
      fulfilled: Enum.filter(required, &MapSet.member?(fulfilled_kinds, &1)),
      missing: Enum.reject(required, &MapSet.member?(fulfilled_kinds, &1))
    }
  end

  @doc """
  Karyawan aktif yang dokumen wajibnya belum lengkap:
  `[%{employee: employee, missing: [kind]}]` terurut nama.
  Karyawan nonaktif tidak masuk hitungan panel.
  """
  def incomplete_employees do
    employees =
      Repo.all(from e in Employee, where: e.active == true, order_by: [asc: e.name])

    fulfilled_by_employee =
      Repo.all(
        from d in EmployeeDocument,
          join: e in Employee,
          on: e.id == d.employee_id,
          where: e.active == true and d.is_current == true and is_nil(d.deleted_at),
          select: {d.employee_id, d.kind},
          distinct: true
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {employee_id, kinds} -> {employee_id, MapSet.new(kinds)} end)

    employees
    |> Enum.map(fn employee ->
      fulfilled = Map.get(fulfilled_by_employee, employee.id, MapSet.new())
      missing = Enum.reject(required_kinds(employee.status), &MapSet.member?(fulfilled, &1))
      %{employee: employee, missing: missing}
    end)
    |> Enum.reject(&(&1.missing == []))
  end

  @doc """
  Dokumen berlaku belum terhapus karyawan aktif yang kedaluwarsa
  dalam `today..today+days` (rentang, supaya server mati beberapa
  hari tidak melewatkan pengingat). Satu query sumber yang sama
  untuk worker P4 dan panel dashboard.
  """
  def expiring(today, days \\ 30) do
    until = Date.add(today, days)

    Repo.all(
      from d in EmployeeDocument,
        join: e in Employee,
        on: e.id == d.employee_id,
        where:
          d.is_current == true and is_nil(d.deleted_at) and e.active == true and
            not is_nil(d.expires_on) and d.expires_on >= ^today and
            d.expires_on <= ^until,
        order_by: [asc: d.expires_on, asc: e.name, asc: d.id],
        preload: [:employee, :uploaded_by]
    )
  end

  @doc "Audit akses dokumen terakhir (Setting → Audit), pelaku ter-preload."
  def list_access_logs(limit \\ 100) do
    Repo.all(
      from log in AccessLog,
        order_by: [desc: log.inserted_at, desc: log.id],
        limit: ^limit,
        preload: [:actor]
    )
  end

  ## Akses (OI-19)

  @doc """
  Satu fungsi keputusan akses per dokumen (spesifikasi §7.2),
  dipakai controller berkas dan daftar UI:

  1. Dokumen terhapus → tidak ada yang boleh.
  2. Pemegang `documents.view`/`documents.manage` → semua jenis.
  3. Pemilik → dokumennya sendiri semua jenis.
  4. Atasan langsung + kind kontrak/sertifikat → boleh.
  5. Selain itu → tidak. Akun nonaktif/menunggu/ditolak tidak
     pernah lolos; atasan dari atasan tidak dapat hak.
  """
  def can_view?(actor, document)

  def can_view?(%User{status: "aktif"} = actor, %EmployeeDocument{} = document) do
    cond do
      not is_nil(document.deleted_at) ->
        false

      Authorization.can?(actor, "documents.view") or
          Authorization.can?(actor, "documents.manage") ->
        true

      true ->
        employee = document_employee(document)

        cond do
          is_nil(employee) -> false
          employee.user_id == actor.id -> true
          document.kind in @supervisor_visible_kinds -> supervisor?(actor, employee)
          true -> false
        end
    end
  end

  def can_view?(_actor, _document), do: false

  defp document_employee(%EmployeeDocument{employee: %Employee{} = employee}), do: employee

  defp document_employee(%EmployeeDocument{employee_id: employee_id}),
    do: Repo.get(Employee, employee_id)

  defp supervisor?(_actor, %Employee{supervisor_id: nil}), do: false

  defp supervisor?(actor, %Employee{supervisor_id: supervisor_id}) do
    Repo.exists?(from e in Employee, where: e.id == ^supervisor_id and e.user_id == ^actor.id)
  end

  @doc "True bila actor boleh upload/ganti/hapus (`documents.manage`, akun aktif)."
  def can_manage?(actor), do: Authorization.can?(actor, "documents.manage")

  ## Audit

  @doc """
  Tulis audit akses dokumen. Controller memanggil ini sebelum byte
  dikirim; `{:error, _}` berarti berkas tidak boleh dikirim.
  """
  def record_access(actor, %EmployeeDocument{} = document, action, reason \\ nil) do
    employee = document_employee(document)

    %AccessLog{}
    |> AccessLog.changeset(%{
      actor_id: actor && actor.id,
      employee_document_id: document.id,
      employee_id: document.employee_id,
      employee_name: employee && employee.name,
      employee_code: employee && employee.employee_code,
      kind: document.kind,
      action: action,
      reason: reason
    })
    |> Repo.insert()
  end

  defp audit!(actor, document, action, reason \\ nil) do
    {:ok, _log} = record_access(actor, document, action, reason)
    :ok
  end

  ## Upload / ganti / hapus

  @doc """
  Upload dokumen baru (seri baru) untuk karyawan. Hanya
  `documents.manage`. `attrs`: kind/title/expires_on/note;
  `file`: `%{binary, content_type, filename}`.

  Urutan: validasi → simpan berkas storage → insert metadata +
  audit satu transaksi; metadata gagal → berkas yatim dihapus.
  """
  def upload(actor, %Employee{} = employee, attrs, file) do
    do_upload(actor, employee, attrs, file, true, nil)
  end

  @doc """
  Upload atas nama proses pelatihan (FR-14 Sprint 16 §6.3):
  validasi berkas, storage IS3 private, pagar produksi, dan audit
  upload persis jalur dokumen biasa; permission yang dicek adalah
  `training.manage` di konteks `Hris.Training` (bukan
  `documents.manage`), audit tetap mencatat aktor HR yang sama.
  `after_insert` opsional dijalankan di dalam transaksi metadata
  yang sama (tautan peserta + notifikasi pelatihan): kembalikan
  `{:ok, _}` atau `{:error, alasan}` untuk me-rollback metadata
  (berkas yatim dibersihkan `store_and_insert/3`).
  """
  def upload_from_training(actor, %Employee{} = employee, attrs, file, after_insert \\ nil) do
    do_upload(actor, employee, attrs, file, false, after_insert)
  end

  defp do_upload(actor, %Employee{} = employee, attrs, file, check_manage, after_insert) do
    with :ok <- if(check_manage, do: ensure_manage(actor), else: :ok),
         :ok <- ensure_storage_ready(),
         {:ok, validated} <- validate_file(file),
         {:ok, changeset} <-
           build_changeset(employee, attrs, validated, actor, version: 1) do
      # ID dialokasikan dulu supaya series_id = id sendiri dalam
      # satu insert (tanpa baris sementara yang bisa bentrok).
      id = next_document_id()
      storage_key = storage_key(employee.id, id, validated.content_type)

      store_and_insert(storage_key, validated, fn ->
        document =
          changeset
          |> Ecto.Changeset.put_change(:id, id)
          |> Ecto.Changeset.put_change(:series_id, id)
          |> Ecto.Changeset.put_change(:storage_key, storage_key)

        Repo.transaction(fn ->
          case Repo.insert(document) do
            {:ok, inserted} ->
              audit!(actor, preload_document(inserted), "upload")
              run_after_insert(after_insert, preload_document(inserted))

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
        end)
      end)
    end
  end

  @doc """
  Ganti versi dokumen: baris baru dalam seri yang sama, jenis tidak
  bisa berubah, versi lama menjadi bukan berlaku dalam transaksi
  yang sama dan berkasnya tidak dihapus (UAT-20). Judul/catatan/
  kedaluwarsa versi baru dari `attrs` (form terisi awal dari versi
  lama). Boleh dari versi mana pun yang belum terhapus, termasuk
  saat seri sedang tidak punya versi berlaku.
  """
  def replace_version(actor, %EmployeeDocument{} = document, attrs, file) do
    do_replace_version(actor, document, attrs, file, true, nil)
  end

  @doc """
  Ganti versi atas nama proses pelatihan (FR-14 Sprint 16 §6.3):
  unggah ulang sertifikat peserta memakai seri dokumen yang sama.
  Permission dicek `training.manage` di konteks pelatihan; sisanya
  persis `replace_version/4` termasuk `after_insert` opsional di
  dalam transaksi metadata (lihat `upload_from_training/5`).
  """
  def replace_version_from_training(
        actor,
        %EmployeeDocument{} = document,
        attrs,
        file,
        after_insert \\ nil
      ) do
    do_replace_version(actor, document, attrs, file, false, after_insert)
  end

  defp do_replace_version(
         actor,
         %EmployeeDocument{} = document,
         attrs,
         file,
         check_manage,
         after_insert
       ) do
    employee = document_employee(document)

    with :ok <- if(check_manage, do: ensure_manage(actor), else: :ok),
         :ok <- ensure_not_deleted(document),
         :ok <- ensure_storage_ready(),
         {:ok, validated} <- validate_file(file),
         {:ok, changeset} <-
           build_changeset(
             employee,
             Map.put(stringify_keys(attrs), "kind", document.kind),
             validated,
             actor,
             version: next_version(document.series_id)
           ) do
      storage_key = storage_key(employee.id, document.series_id, validated.content_type)

      store_and_insert(storage_key, validated, fn ->
        new_document =
          changeset
          |> Ecto.Changeset.put_change(:series_id, document.series_id)
          |> Ecto.Changeset.put_change(:storage_key, storage_key)

        Repo.transaction(fn ->
          # Versi berlaku lama turun dulu dalam transaksi yang sama;
          # partial unique index menolak dua current satu seri.
          Repo.update_all(
            from(d in EmployeeDocument,
              where:
                d.series_id == ^document.series_id and d.is_current == true and
                  is_nil(d.deleted_at)
            ),
            set: [is_current: false, updated_at: DateTime.utc_now(:second)]
          )

          case Repo.insert(new_document) do
            {:ok, inserted} ->
              audit!(actor, preload_document(inserted), "ganti")
              run_after_insert(after_insert, preload_document(inserted))

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
        end)
      end)
    end
  end

  @doc """
  Hapus manual beralasan (OI-21): hanya `documents.manage`, alasan
  wajib. Audit + tombstone satu transaksi, lalu objek storage
  dihapus; objek gagal dihapus dicatat log dan tidak membatalkan
  tombstone. Menghapus versi current tidak menghidupkan versi lama.
  """
  def delete(actor, %EmployeeDocument{} = document, reason) do
    reason = if is_binary(reason), do: String.trim(reason), else: ""

    with :ok <- ensure_manage(actor),
         :ok <- ensure_not_deleted(document),
         :ok <- ensure_reason(reason) do
      result =
        Repo.transaction(fn ->
          changeset =
            Ecto.Changeset.change(document, %{
              deleted_at: DateTime.utc_now(:second),
              deleted_by_id: actor.id,
              delete_reason: reason
            })

          case Repo.update(changeset) do
            {:ok, deleted} ->
              audit!(actor, preload_document(deleted), "hapus", reason)
              preload_document(deleted)

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
        end)

      case result do
        {:ok, deleted} ->
          case Storage.delete(document.storage_key) do
            :ok ->
              :ok

            {:error, storage_reason} ->
              Logger.warning(
                "Objek dokumen karyawan gagal dihapus dari storage " <>
                  "(document_id=#{document.id}): #{inspect(storage_reason)}. " <>
                  "Tombstone tetap berlaku; berkas yatim dibersihkan operasional."
              )
          end

          {:ok, deleted}

        {:error, _} = error ->
          error
      end
    end
  end

  defp ensure_manage(actor) do
    if can_manage?(actor), do: :ok, else: {:error, :unauthorized}
  end

  defp ensure_not_deleted(%EmployeeDocument{deleted_at: nil}), do: :ok
  defp ensure_not_deleted(_document), do: {:error, :already_deleted}

  defp ensure_reason(""), do: {:error, :delete_reason_required}
  defp ensure_reason(_reason), do: :ok

  @doc """
  Pagar pengaman produksi (spesifikasi §5.3): upload diblokir bila
  produksi belum S3 terkonfigurasi. Dev/test lokal tetap boleh.
  """
  def storage_blocked?, do: Storage.production_warning?()

  defp ensure_storage_ready do
    if storage_blocked?(), do: {:error, :storage_not_configured}, else: :ok
  end

  defp next_document_id do
    %{rows: [[id]]} =
      Repo.query!("SELECT nextval(pg_get_serial_sequence('employee_documents', 'id'))")

    id
  end

  defp next_version(series_id) do
    (Repo.one(
       from d in EmployeeDocument,
         where: d.series_id == ^series_id,
         select: max(d.version)
     ) || 0) + 1
  end

  defp build_changeset(employee, attrs, validated, actor, version: version) do
    attrs = stringify_keys(attrs)

    document = %EmployeeDocument{
      employee_id: employee.id,
      version: version,
      is_current: true,
      original_filename: validated.filename,
      storage_key: "pending",
      content_type: validated.content_type,
      byte_size: byte_size(validated.binary),
      uploaded_by_id: actor.id
    }

    changeset =
      EmployeeDocument.changeset(document, %{
        "kind" => attrs["kind"],
        "title" => attrs["title"],
        "expires_on" => normalize_date(attrs["expires_on"]),
        "note" => attrs["note"]
      })

    # Tanggal kedaluwarsa tidak valid tidak boleh diam-diam kosong.
    changeset =
      if invalid_date?(attrs["expires_on"]) do
        Ecto.Changeset.add_error(changeset, :expires_on, "tanggal kedaluwarsa tidak valid")
      else
        changeset
      end

    if changeset.valid?, do: {:ok, changeset}, else: {:error, changeset}
  end

  # Callback proses pelatihan di dalam transaksi metadata dokumen:
  # {:error, _} me-rollback metadata + audit, berkas yatim
  # dibersihkan store_and_insert/3.
  defp run_after_insert(nil, document), do: document

  defp run_after_insert(after_insert, document) when is_function(after_insert, 1) do
    case after_insert.(document) do
      {:ok, _result} -> document
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp store_and_insert(storage_key, validated, insert_fun) do
    case Storage.put(storage_key, validated.binary, validated.content_type) do
      :ok ->
        try do
          case insert_fun.() do
            {:ok, document} ->
              {:ok, document}

            {:error, reason} ->
              # Metadata gagal: berkas yatim dibersihkan (pola surat dokter).
              Storage.delete(storage_key)
              {:error, reason}
          end
        rescue
          error ->
            Storage.delete(storage_key)
            reraise error, __STACKTRACE__
        end

      {:error, reason} ->
        {:error, {:storage_failed, reason}}
    end
  end

  defp storage_key(employee_id, series_id, content_type) do
    ext = Map.get(@content_types, content_type, "bin")
    unique = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
    "employee-documents/#{employee_id}/#{series_id}/#{unique}.#{ext}"
  end

  ## Validasi berkas (OI-22)

  @doc """
  Validasi berkas upload berlapis, tidak percaya browser:
  ekstensi nama berkas, content-type, magic bytes cocok format
  yang diklaim, ukuran nyata <= 10 MB.

  Mengembalikan `{:ok, %{binary, content_type, filename}}` dengan
  content-type hasil validasi server, atau `{:error, atom}`:
  `:document_file_required | :document_invalid_type |
  :document_content_mismatch | :document_too_large`.
  """
  def validate_file(%{binary: binary, content_type: content_type, filename: filename})
      when is_binary(binary) and is_binary(filename) do
    content_type = normalize_content_type(content_type)
    extension = filename |> Path.extname() |> String.trim_leading(".") |> String.downcase()

    cond do
      byte_size(binary) == 0 ->
        {:error, :document_file_required}

      byte_size(binary) > @max_bytes ->
        {:error, :document_too_large}

      content_type not in allowed_content_types() or
          Map.get(@extensions, extension) != content_type ->
        {:error, :document_invalid_type}

      not magic_bytes_match?(content_type, binary) ->
        {:error, :document_content_mismatch}

      true ->
        {:ok, %{binary: binary, content_type: content_type, filename: filename}}
    end
  end

  def validate_file(_file), do: {:error, :document_file_required}

  defp normalize_content_type(content_type) when is_binary(content_type) do
    content_type |> String.split(";") |> hd() |> String.trim() |> String.downcase()
  end

  defp normalize_content_type(_content_type), do: nil

  defp magic_bytes_match?("image/jpeg", <<0xFF, 0xD8, 0xFF, _rest::binary>>), do: true

  defp magic_bytes_match?(
         "image/png",
         <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, _rest::binary>>
       ),
       do: true

  defp magic_bytes_match?(
         "image/webp",
         <<"RIFF", _size::binary-size(4), "WEBP", _rest::binary>>
       ),
       do: true

  defp magic_bytes_match?("application/pdf", <<"%PDF-", _rest::binary>>), do: true
  defp magic_bytes_match?(_content_type, _binary), do: false

  @doc """
  Nama berkas asli dibersihkan untuk header unduhan: tanpa path,
  tanpa karakter kontrol/quote/backslash (anti header injection).
  """
  def clean_filename(filename) when is_binary(filename) do
    cleaned =
      filename
      |> String.replace("\\", "/")
      |> Path.basename()
      |> String.replace(~r/[\x00-\x1F\x7F"]/, "")
      |> String.trim()

    if cleaned in ["", ".", ".."], do: "dokumen", else: cleaned
  end

  def clean_filename(_filename), do: "dokumen"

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

  defp normalize_date(%Date{} = date), do: date
  defp normalize_date(nil), do: nil
  defp normalize_date(""), do: nil

  defp normalize_date(value) when is_binary(value) do
    case Date.from_iso8601(String.trim(value)) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp normalize_date(_value), do: nil

  defp invalid_date?(value) when value in [nil, ""], do: false
  defp invalid_date?(%Date{}), do: false
  defp invalid_date?(value) when is_binary(value), do: is_nil(normalize_date(value))
  defp invalid_date?(_value), do: true
end
