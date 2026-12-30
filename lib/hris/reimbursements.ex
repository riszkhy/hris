defmodule Hris.Reimbursements do
  @moduledoc """
  Reimbursement (FR-24 Sprint 24 tahap 1, spesifikasi 30 Des 2026
  + default usulan disetujui Riszkhy).

  - Kategori konfigurasi HR (`reimbursement.manage`): batas per
    klaim/bulan kosong = tanpa batas (OI-79 tidak dikarang),
    `taxable` default false (penggantian berbukti riil bukan
    objek PPh 21; kategori berbatasan kenikmatan konfirmasi
    HR/ahli OI-83), wajib atasan atau langsung HR. Seed 6 label
    lewat bootstrap idempoten tanpa tanggal/Tzdata.
  - Klaim: bukti struk wajib jalur dokumen FR-11 (10 MB, magic
    bytes, IS3 privat, blokir produksi bila storage bukan S3),
    hash SHA-256 anti dobel lintas pemilik, peringatan dobel
    nominal+tanggal+kategori 30 hari untuk penyetuju, tanggal
    tidak masa depan + backdate maks 60 hari, HR input atas nama
    ditandai `input_by_hr`.
  - Alur menunggu_atasan -> menunggu_hr -> disetujui -> cair /
    ditolak beralasan / dibatalkan pengaju sebelum disetujui.
    Tanpa atasan -> langsung HR berpenanda. Setujui sebagian
    beralasan. Anti persetujuan klaim sendiri di semua tahap.
  - Cair default via payroll: baris penyesuaian otomatis
    kategori `reimbursement` di `Hris.Payroll` (idempoten,
    `reimbursement_claim_id` unik, cair hanya run terbit).
    Transfer manual: tanggal + metode + bukti opsional, tidak
    masuk slip.
  - Akses bukti satu fungsi `access/2`: pemilik, atasan
    penyetuju klaim, pemegang `reimbursement.manage`. Audit
    sebelum byte dikirim controller.
  - Notifikasi kategori `reimbursement`, email tanpa nominal.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Hris.Accounts.User
  alias Hris.Attendance
  alias Hris.Attendance.Storage
  alias Hris.Authorization
  alias Hris.Documents
  alias Hris.Employees.Employee
  alias Hris.Notifications
  alias Hris.Notifications.Events
  alias Hris.Payroll.Adjustment
  alias Hris.Reimbursements.{AccessLog, Category, Claim, ClaimHistory}
  alias Hris.Repo

  @seed_categories [
    "Transport operasional",
    "Konsumsi rapat/tamu",
    "Alat & bahan kerja",
    "Perjalanan dinas",
    "Komunikasi",
    "Lainnya"
  ]

  @backdate_max_days 60
  @waiting_statuses ~w(menunggu_atasan menunggu_hr)

  def seed_category_names, do: @seed_categories
  def backdate_max_days, do: @backdate_max_days
  def can_manage?(user), do: Authorization.can?(user, "reimbursement.manage")

  ## Kategori

  @doc """
  Seed 6 kategori label spec, idempoten, TANPA tanggal/Tzdata
  (bootstrap boot — pelajaran Sprint 23). Hanya bila tabel
  kosong: kategori yang dihapus/diubah HR tidak bangkit lagi,
  suntingan HR tidak ditimpa. Batas kosong = tanpa batas.
  """
  def seed_default_categories! do
    if Repo.aggregate(Category, :count) == 0 do
      @seed_categories
      |> Enum.with_index(1)
      |> Enum.each(fn {name, sort_order} ->
        %Category{}
        |> Category.changeset(%{name: name, active: true, sort_order: sort_order})
        |> Repo.insert(on_conflict: :nothing, conflict_target: [:name])
      end)
    end

    list_categories()
  end

  @doc "Semua kategori urut sort_order+nama (seed bila tabel kosong)."
  def list_categories(opts \\ []) do
    categories =
      Repo.all(
        from c in Category,
          order_by: [asc: c.sort_order, asc: c.name],
          preload: [:updated_by]
      )

    categories = if categories == [], do: seed_default_categories!(), else: categories

    if Keyword.get(opts, :active_only, false) do
      Enum.filter(categories, & &1.active)
    else
      categories
    end
  end

  def get_category(id) do
    case parse_id(id) do
      nil -> nil
      int -> Repo.get(Category, int)
    end
  end

  def create_category(actor, attrs) do
    if can_manage?(actor) do
      attrs =
        attrs
        |> stringify_keys()
        |> Map.take(~w(name active max_per_claim max_per_month taxable requires_supervisor))
        |> normalize_category_attrs()
        |> Map.put("updated_by_id", actor.id)
        |> Map.put_new("sort_order", next_sort_order())

      %Category{} |> Category.changeset(attrs) |> Repo.insert()
    else
      {:error, :unauthorized}
    end
  end

  def update_category(actor, %Category{} = category, attrs) do
    if can_manage?(actor) do
      attrs =
        attrs
        |> stringify_keys()
        |> Map.take(~w(name active max_per_claim max_per_month taxable requires_supervisor))
        |> normalize_category_attrs()
        |> Map.put("updated_by_id", actor.id)

      category |> Category.changeset(attrs) |> Repo.update()
    else
      {:error, :unauthorized}
    end
  end

  @doc "Hapus kategori hanya bila belum pernah dipakai klaim; yang sudah dipakai nonaktifkan saja."
  def delete_category(actor, %Category{} = category) do
    cond do
      not can_manage?(actor) ->
        {:error, :unauthorized}

      Repo.exists?(from c in Claim, where: c.category_id == ^category.id) ->
        {:error, :category_in_use}

      true ->
        Repo.delete(category)
    end
  end

  defp next_sort_order do
    (Repo.one(from c in Category, select: max(c.sort_order)) || 0) + 1
  end

  # Batas kosong dari form = nil (tanpa batas), bukan 0.
  defp normalize_category_attrs(attrs) do
    Enum.reduce(~w(max_per_claim max_per_month), attrs, fn key, acc ->
      case Map.get(acc, key) do
        value when value in [nil, ""] -> Map.put(acc, key, nil)
        _value -> acc
      end
    end)
  end

  ## Baca klaim

  defp preload_claim(nil), do: nil

  defp preload_claim(%Claim{} = claim) do
    Repo.preload(claim, [
      :employee,
      :category,
      :supervisor,
      :submitted_by,
      :supervisor_decided_by,
      :hr_decided_by,
      :paid_by,
      :paid_payroll_run,
      payroll_adjustment: :payroll_run,
      history: :actor
    ])
  end

  def get_claim(id) do
    case parse_id(id) do
      nil -> nil
      int -> Claim |> Repo.get(int) |> preload_claim()
    end
  end

  def get_claim!(id), do: Claim |> Repo.get!(id) |> preload_claim()

  defp claim_query do
    from c in Claim,
      order_by: [desc: c.inserted_at, desc: c.id],
      preload: [
        :employee,
        :category,
        :supervisor,
        payroll_adjustment: :payroll_run,
        history: :actor
      ]
  end

  @doc "Klaim milik karyawan, terbaru dulu."
  def list_for_employee(employee_id) do
    Repo.all(from c in claim_query(), where: c.employee_id == ^employee_id)
  end

  @doc "Antrean atasan: klaim bawahan snapshot menunggu atasan ini."
  def list_supervisor_queue(supervisor_employee_id) do
    Repo.all(
      from c in claim_query(),
        where: c.supervisor_id == ^supervisor_employee_id and c.status == "menunggu_atasan",
        order_by: [asc: c.inserted_at, asc: c.id]
    )
  end

  @doc "Antrean HR: menunggu HR (termasuk tanpa atasan/langsung HR)."
  def list_hr_queue do
    Repo.all(
      from c in claim_query(),
        where: c.status == "menunggu_hr",
        order_by: [asc: c.inserted_at, asc: c.id]
    )
  end

  @doc "Klaim disetujui belum cair (panel HR; karyawan keluar tetap tampil)."
  def list_unpaid do
    Repo.all(
      from c in claim_query(),
        where: c.status == "disetujui",
        order_by: [asc: c.hr_decided_at, asc: c.id]
    )
  end

  @doc "Semua klaim untuk panel HR, filter opsional status/kategori/karyawan."
  def list_claims(opts \\ []) do
    query = claim_query()

    query =
      case Keyword.get(opts, :status) do
        status when status in [nil, ""] -> query
        status -> where(query, [c], c.status == ^status)
      end

    query =
      case Keyword.get(opts, :category_id) do
        id when id in [nil, ""] -> query
        id -> where(query, [c], c.category_id == ^parse_id(id))
      end

    Repo.all(query)
  end

  @doc """
  Peringatan dobel untuk penyetuju (bukan blokir): klaim lain
  karyawan sama, kategori sama, nominal + tanggal pengeluaran
  sama, diajukan dalam 30 hari, belum ditolak/dibatalkan.
  """
  def duplicate_suspects(%Claim{} = claim) do
    since = DateTime.add(claim.inserted_at, -30 * 86_400, :second)
    until = DateTime.add(claim.inserted_at, 30 * 86_400, :second)

    query =
      from c in Claim,
        where:
          c.id != ^claim.id and c.employee_id == ^claim.employee_id and
            c.amount == ^claim.amount and c.expense_date == ^claim.expense_date and
            c.status not in ["ditolak", "dibatalkan"] and
            c.inserted_at >= ^since and c.inserted_at <= ^until,
        order_by: [asc: c.inserted_at],
        preload: [:employee]

    query =
      if claim.category_id do
        where(query, [c], c.category_id == ^claim.category_id)
      else
        where(query, [c], c.category_name == ^claim.category_name)
      end

    Repo.all(query)
  end

  @doc "Peta claim_id => jumlah peringatan dobel, untuk daftar antrean."
  def duplicate_counts(claims) do
    Map.new(claims, fn claim -> {claim.id, length(duplicate_suspects(claim))} end)
  end

  ## Akses bukti (satu fungsi)

  @doc """
  Satu fungsi keputusan akses klaim/bukti (FR-24):
  `:manage` pemegang reimbursement.manage, `:owner` pemilik,
  `:supervisor` atasan penyetuju snapshot, else `:none`.
  Akun nonaktif tidak pernah lolos.
  """
  def access(actor, claim)

  def access(%User{status: "aktif"} = actor, %Claim{} = claim) do
    employee = claim_employee(claim)

    cond do
      can_manage?(actor) -> :manage
      employee && employee.user_id == actor.id -> :owner
      supervisor_user?(actor, claim) -> :supervisor
      true -> :none
    end
  end

  def access(_actor, _claim), do: :none

  def can_view_receipt?(actor, claim), do: access(actor, claim) != :none

  defp claim_employee(%Claim{employee: %Employee{} = employee}), do: employee
  defp claim_employee(%Claim{employee_id: id}), do: Repo.get(Employee, id)

  defp supervisor_user?(_actor, %Claim{supervisor_id: nil}), do: false

  defp supervisor_user?(actor, %Claim{supervisor_id: supervisor_id}) do
    Repo.exists?(from e in Employee, where: e.id == ^supervisor_id and e.user_id == ^actor.id)
  end

  @doc "Audit akses bukti; controller memanggil sebelum byte dikirim."
  def record_access(actor, %Claim{} = claim, kind, action) do
    employee = claim_employee(claim)

    %AccessLog{}
    |> AccessLog.changeset(%{
      claim_id: claim.id,
      employee_id: claim.employee_id,
      employee_name: employee && employee.name,
      employee_code: employee && employee.employee_code,
      kind: kind,
      action: action,
      actor_id: actor && actor.id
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

  ## Pengajuan

  @doc """
  Ajukan klaim untuk `employee` oleh `actor`. `opts`:
  `input_by_hr: true` (actor wajib reimbursement.manage, ditandai)
  atau pengajuan sendiri (employee.user_id harus actor).
  `today` untuk uji. Bukti wajib; gagal simpan = klaim tidak lahir.
  """
  def create_claim(actor, %Employee{} = employee, attrs, file, opts \\ []) do
    input_by_hr = Keyword.get(opts, :input_by_hr, false)
    today = Keyword.get(opts, :today, Attendance.jakarta_today())
    attrs = stringify_keys(attrs)

    with :ok <- ensure_submitter(actor, employee, input_by_hr),
         :ok <- ensure_storage_ready(),
         {:ok, validated} <- Documents.validate_file(file),
         {:ok, category} <- fetch_active_category(attrs["category_id"]),
         {:ok, expense_date} <- parse_expense_date(attrs["expense_date"], today),
         {:ok, amount} <- parse_amount(attrs["amount"]),
         :ok <- ensure_purpose(attrs["purpose"]),
         :ok <- ensure_within_caps(category, employee, expense_date, amount),
         :ok <- ensure_receipt_unique(validated) do
      sha256 = sha256_hex(validated.binary)
      storage_key = storage_key(employee.id, "bukti", validated.content_type)

      supervisor_id = if category.requires_supervisor, do: employee.supervisor_id
      supervisor_missing = category.requires_supervisor and is_nil(employee.supervisor_id)

      status =
        if category.requires_supervisor and not is_nil(employee.supervisor_id),
          do: "menunggu_atasan",
          else: "menunggu_hr"

      claim_attrs = %{
        employee_id: employee.id,
        category_id: category.id,
        category_name: category.name,
        taxable: category.taxable,
        requires_supervisor: category.requires_supervisor,
        supervisor_id: supervisor_id,
        supervisor_missing: supervisor_missing,
        expense_date: expense_date,
        amount: amount,
        purpose: String.trim(to_string(attrs["purpose"])),
        status: status,
        input_by_hr: input_by_hr,
        submitted_by_id: actor.id,
        receipt_storage_key: storage_key,
        receipt_filename: validated.filename,
        receipt_content_type: validated.content_type,
        receipt_byte_size: byte_size(validated.binary),
        receipt_sha256: sha256
      }

      store_and_insert(storage_key, validated, fn ->
        Notifications.transact(fn ->
          with {:ok, claim} <- insert_claim(claim_attrs),
               :ok <- insert_history(claim, "diajukan", nil, status, nil, actor) do
            _ = Events.reimbursement_created(claim)
            {:ok, preload_claim(claim)}
          end
        end)
      end)
    end
  end

  defp insert_claim(attrs) do
    case %Claim{} |> Claim.changeset(attrs) |> Repo.insert() do
      {:ok, claim} -> {:ok, claim}
      {:error, changeset} -> {:error, claim_insert_error(changeset)}
    end
  end

  # Bentrok hash parsial unik (balapan dua pengajuan) = pesan dobel.
  defp claim_insert_error(changeset) do
    if Keyword.has_key?(changeset.errors, :receipt_sha256) do
      :duplicate_receipt
    else
      changeset
    end
  end

  defp ensure_submitter(actor, _employee, true) do
    if can_manage?(actor), do: :ok, else: {:error, :unauthorized}
  end

  defp ensure_submitter(%User{status: "aktif", id: id}, %Employee{user_id: id}, false), do: :ok
  defp ensure_submitter(_actor, _employee, false), do: {:error, :not_own_claim}

  defp fetch_active_category(id) do
    case get_category(id) do
      %Category{active: true} = category -> {:ok, category}
      %Category{} -> {:error, :category_inactive}
      nil -> {:error, :category_not_found}
    end
  end

  defp parse_expense_date(value, today) do
    date =
      case value do
        %Date{} = date -> date
        value when is_binary(value) -> Date.from_iso8601(String.trim(value)) |> elem_or_nil()
        _other -> nil
      end

    cond do
      is_nil(date) -> {:error, :expense_date_invalid}
      Date.compare(date, today) == :gt -> {:error, :expense_date_future}
      Date.diff(today, date) > @backdate_max_days -> {:error, :expense_date_too_old}
      true -> {:ok, date}
    end
  end

  defp elem_or_nil({:ok, value}), do: value
  defp elem_or_nil(_other), do: nil

  defp parse_amount(value) when is_integer(value) and value > 0, do: {:ok, value}

  defp parse_amount(value) when is_binary(value) do
    cleaned = value |> String.replace(~r/[^0-9]/, "")

    case Integer.parse(cleaned) do
      {amount, ""} when amount > 0 -> {:ok, amount}
      _other -> {:error, :amount_invalid}
    end
  end

  defp parse_amount(_value), do: {:error, :amount_invalid}

  defp ensure_purpose(purpose) do
    if is_binary(purpose) and String.length(String.trim(purpose)) >= 3 do
      :ok
    else
      {:error, :purpose_required}
    end
  end

  defp ensure_within_caps(category, employee, expense_date, amount) do
    cond do
      category.max_per_claim && amount > category.max_per_claim ->
        {:error, {:over_claim_cap, category.max_per_claim}}

      category.max_per_month &&
          monthly_total(category, employee, expense_date) + amount > category.max_per_month ->
        {:error, {:over_monthly_cap, category.max_per_month}}

      true ->
        :ok
    end
  end

  # Total bulan tanggal pengeluaran: klaim hidup kategori sama,
  # nominal disetujui bila ada else diajukan.
  defp monthly_total(category, employee, expense_date) do
    first = Date.beginning_of_month(expense_date)
    last = Date.end_of_month(expense_date)

    Repo.all(
      from c in Claim,
        where:
          c.employee_id == ^employee.id and c.category_id == ^category.id and
            c.expense_date >= ^first and c.expense_date <= ^last and
            c.status not in ["ditolak", "dibatalkan"],
        select: {c.amount, c.approved_amount}
    )
    |> Enum.map(fn {amount, approved} -> approved || amount end)
    |> Enum.sum()
  end

  defp ensure_receipt_unique(validated) do
    sha256 = sha256_hex(validated.binary)

    exists =
      Repo.exists?(
        from c in Claim,
          where: c.receipt_sha256 == ^sha256 and c.status not in ["ditolak", "dibatalkan"]
      )

    if exists, do: {:error, :duplicate_receipt}, else: :ok
  end

  defp sha256_hex(binary), do: :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower)

  defp storage_key(employee_id, kind, content_type) do
    ext =
      Map.get(
        %{
          "image/jpeg" => "jpg",
          "image/png" => "png",
          "image/webp" => "webp",
          "application/pdf" => "pdf"
        },
        content_type,
        "bin"
      )

    unique = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
    "reimbursement/#{employee_id}/#{kind}/#{unique}.#{ext}"
  end

  @doc "Pagar produksi jalur dokumen: upload diblokir bila storage bukan S3."
  def storage_blocked?, do: Documents.storage_blocked?()

  defp ensure_storage_ready do
    if storage_blocked?(), do: {:error, :storage_not_configured}, else: :ok
  end

  defp store_and_insert(storage_key, validated, insert_fun) do
    case Storage.put(storage_key, validated.binary, validated.content_type) do
      :ok ->
        try do
          case insert_fun.() do
            {:ok, claim} ->
              {:ok, claim}

            {:error, reason} ->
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

  ## Persetujuan atasan

  def approve_supervisor(%Claim{} = claim, %Employee{} = supervisor_employee, user) do
    with :ok <- ensure_supervisor_stage(claim, supervisor_employee, user) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_claim(claim, %{
                 status: "menunggu_hr",
                 supervisor_decided_by_id: user.id,
                 supervisor_decided_at: Attendance.utc_now()
               }),
             :ok <-
               insert_history(
                 updated,
                 "disetujui_atasan",
                 claim.status,
                 "menunggu_hr",
                 nil,
                 user
               ) do
          _ = Events.reimbursement_supervisor_approved(updated, user.id)
          {:ok, preload_claim(updated)}
        end
      end)
    end
  end

  def reject_supervisor(%Claim{} = claim, %Employee{} = supervisor_employee, user, reason) do
    with :ok <- ensure_supervisor_stage(claim, supervisor_employee, user),
         :ok <- ensure_reason(reason) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_claim(claim, %{
                 status: "ditolak",
                 rejection_reason: String.trim(reason),
                 supervisor_decided_by_id: user.id,
                 supervisor_decided_at: Attendance.utc_now()
               }),
             :ok <-
               insert_history(
                 updated,
                 "ditolak_atasan",
                 claim.status,
                 "ditolak",
                 String.trim(reason),
                 user
               ) do
          _ = Events.reimbursement_rejected(updated, user.id)
          {:ok, preload_claim(updated)}
        end
      end)
    end
  end

  defp ensure_supervisor_stage(claim, supervisor_employee, user) do
    cond do
      claim.status != "menunggu_atasan" -> {:error, :invalid_status}
      supervisor_employee.id == claim.employee_id -> {:error, :cannot_approve_own}
      supervisor_employee.id != claim.supervisor_id -> {:error, :not_supervisor}
      supervisor_employee.user_id != user.id -> {:error, :not_supervisor}
      true -> :ok
    end
  end

  ## Persetujuan HR

  @doc """
  Setujui tahap HR (`reimbursement.manage`, bukan klaim sendiri).
  `attrs`: approved_amount opsional (kosong = penuh; sebagian
  wajib partial_reason), payout_method payroll (default) |
  transfer_manual.
  """
  def approve_hr(%Claim{} = claim, user, attrs \\ %{}) do
    attrs = stringify_keys(attrs)

    with :ok <- ensure_hr_stage(claim, user),
         {:ok, approved_amount, partial_reason} <- parse_approval_amount(claim, attrs),
         {:ok, payout_method} <- parse_payout_method(attrs["payout_method"]) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_claim(claim, %{
                 status: "disetujui",
                 approved_amount: approved_amount,
                 partial_reason: partial_reason,
                 payout_method: payout_method,
                 hr_decided_by_id: user.id,
                 hr_decided_at: Attendance.utc_now()
               }),
             :ok <-
               insert_history(
                 updated,
                 "disetujui_hr",
                 claim.status,
                 "disetujui",
                 partial_reason,
                 user
               ) do
          _ = Events.reimbursement_approved(updated, user.id)
          {:ok, preload_claim(updated)}
        end
      end)
    end
  end

  def reject_hr(%Claim{} = claim, user, reason) do
    with :ok <- ensure_hr_stage(claim, user),
         :ok <- ensure_reason(reason) do
      Notifications.transact(fn ->
        with {:ok, updated} <-
               update_claim(claim, %{
                 status: "ditolak",
                 rejection_reason: String.trim(reason),
                 hr_decided_by_id: user.id,
                 hr_decided_at: Attendance.utc_now()
               }),
             :ok <-
               insert_history(
                 updated,
                 "ditolak_hr",
                 claim.status,
                 "ditolak",
                 String.trim(reason),
                 user
               ) do
          _ = Events.reimbursement_rejected(updated, user.id)
          {:ok, preload_claim(updated)}
        end
      end)
    end
  end

  defp ensure_hr_stage(claim, user) do
    employee = claim_employee(claim)

    cond do
      not can_manage?(user) -> {:error, :unauthorized}
      claim.status != "menunggu_hr" -> {:error, :invalid_status}
      employee && employee.user_id == user.id -> {:error, :cannot_approve_own}
      true -> :ok
    end
  end

  defp parse_approval_amount(claim, attrs) do
    raw = attrs["approved_amount"]
    reason = attrs["partial_reason"]

    cond do
      raw in [nil, ""] ->
        {:ok, claim.amount, nil}

      true ->
        case parse_amount(raw) do
          {:ok, amount} when amount > claim.amount ->
            {:error, :approved_over_claimed}

          {:ok, amount} when amount < claim.amount ->
            if is_binary(reason) and String.trim(reason) != "" do
              {:ok, amount, String.trim(reason)}
            else
              {:error, :partial_reason_required}
            end

          {:ok, amount} ->
            {:ok, amount, nil}

          {:error, _reason} ->
            {:error, :amount_invalid}
        end
    end
  end

  defp parse_payout_method(value) when value in [nil, "", "payroll"], do: {:ok, "payroll"}
  defp parse_payout_method("transfer_manual"), do: {:ok, "transfer_manual"}
  defp parse_payout_method(_value), do: {:error, :payout_method_invalid}

  ## Batal pengaju

  @doc "Batalkan sebelum disetujui: pemilik atau penginput HR atas nama."
  def cancel_claim(%Claim{} = claim, user, reason \\ nil) do
    employee = claim_employee(claim)

    cond do
      claim.status not in @waiting_statuses ->
        {:error, :invalid_status}

      not ((employee && employee.user_id == user.id) or claim.submitted_by_id == user.id) ->
        {:error, :not_own_claim}

      true ->
        reason = if is_binary(reason) and String.trim(reason) != "", do: String.trim(reason)

        Notifications.transact(fn ->
          with {:ok, updated} <- update_claim(claim, %{status: "dibatalkan"}),
               :ok <-
                 insert_history(updated, "dibatalkan", claim.status, "dibatalkan", reason, user) do
            _ = Events.reimbursement_cancelled(updated, user.id)
            {:ok, preload_claim(updated)}
          end
        end)
    end
  end

  ## Cair transfer manual

  @doc """
  Tandai cair transfer manual: klaim disetujui jalur
  transfer_manual, tanggal + metode wajib, bukti opsional
  (jalur dokumen yang sama). Tidak masuk slip.
  """
  def mark_paid_manual(%Claim{} = claim, user, attrs, file \\ nil) do
    attrs = stringify_keys(attrs)
    employee = claim_employee(claim)

    with :ok <- ensure_manual_payout(claim, user, employee),
         {:ok, paid_on} <- parse_paid_on(attrs["paid_on"]),
         :ok <- ensure_payout_note(attrs["payout_note"]),
         {:ok, validated} <- validate_optional_proof(file) do
      if validated do
        storage_key = storage_key(claim.employee_id, "bukti-transfer", validated.content_type)

        store_and_insert(storage_key, validated, fn ->
          do_mark_paid_manual(claim, user, paid_on, attrs, %{
            proof_storage_key: storage_key,
            proof_filename: validated.filename,
            proof_content_type: validated.content_type,
            proof_byte_size: byte_size(validated.binary),
            proof_sha256: sha256_hex(validated.binary)
          })
        end)
      else
        do_mark_paid_manual(claim, user, paid_on, attrs, %{})
      end
    end
  end

  defp ensure_manual_payout(claim, user, employee) do
    cond do
      not can_manage?(user) -> {:error, :unauthorized}
      claim.status != "disetujui" -> {:error, :invalid_status}
      claim.payout_method != "transfer_manual" -> {:error, :payout_via_payroll}
      employee && employee.user_id == user.id -> {:error, :cannot_approve_own}
      true -> :ok
    end
  end

  defp parse_paid_on(value) do
    date =
      case value do
        %Date{} = date ->
          date

        value when is_binary(value) ->
          value |> String.trim() |> Date.from_iso8601() |> elem_or_nil()

        _other ->
          nil
      end

    cond do
      is_nil(date) -> {:error, :paid_on_invalid}
      Date.compare(date, Attendance.jakarta_today()) == :gt -> {:error, :paid_on_future}
      true -> {:ok, date}
    end
  end

  defp ensure_payout_note(note) do
    if is_binary(note) and String.trim(note) != "",
      do: :ok,
      else: {:error, :payout_note_required}
  end

  defp validate_optional_proof(nil), do: {:ok, nil}

  defp validate_optional_proof(file) do
    with :ok <- ensure_storage_ready() do
      Documents.validate_file(file)
    end
  end

  defp do_mark_paid_manual(claim, user, paid_on, attrs, proof_attrs) do
    Notifications.transact(fn ->
      updates =
        Map.merge(proof_attrs, %{
          status: "cair",
          paid_on: paid_on,
          payout_note: String.trim(attrs["payout_note"]),
          paid_by_id: user.id
        })

      with {:ok, updated} <- update_claim(claim, updates),
           :ok <-
             insert_history(
               updated,
               "cair_transfer",
               claim.status,
               "cair",
               String.trim(attrs["payout_note"]),
               user
             ) do
        _ = Events.reimbursement_paid(updated, user.id)
        {:ok, preload_claim(updated)}
      end
    end)
  end

  ## Integrasi payroll (dipanggil Hris.Payroll di transaksinya)

  @doc """
  Klaim disetujui jalur payroll belum punya baris penyesuaian,
  untuk karyawan yang akan menerima slip run ini dan tidak
  dikecualikan. Anti dobel antar-run lewat unik
  `reimbursement_claim_id`.
  """
  def approved_payroll_claims(employee_ids, excluded_ids \\ []) do
    Repo.all(
      from c in Claim,
        left_join: a in Adjustment,
        on: a.reimbursement_claim_id == c.id,
        where:
          c.status == "disetujui" and c.payout_method == "payroll" and
            c.employee_id in ^employee_ids and c.employee_id not in ^excluded_ids and
            is_nil(a.id),
        order_by: [asc: c.hr_decided_at, asc: c.id],
        preload: [:employee]
    )
  end

  @doc "Klaim disetujui jalur payroll karyawan ber-slip yang belum masuk run mana pun."
  def pending_payroll_claims(employee_ids) do
    approved_payroll_claims(employee_ids)
  end

  @doc "Catat klaim masuk run draf (riwayat saja, status tetap disetujui)."
  def record_entered_run!(%Claim{} = claim, run, actor) do
    :ok =
      insert_history(
        claim,
        "masuk_run",
        claim.status,
        claim.status,
        "Run payroll gajian #{Date.to_iso8601(run.payday_date)}",
        actor
      )

    :ok
  end

  @doc "Catat klaim dilepas dari run (run dihapus/dikecualikan saat terbit)."
  def record_released_from_run!(%Claim{} = claim, run, actor, reason) do
    :ok =
      insert_history(
        claim,
        "dilepas_dari_run",
        claim.status,
        claim.status,
        "#{reason} (run gajian #{Date.to_iso8601(run.payday_date)})",
        actor
      )

    :ok
  end

  @doc """
  Tandai cair karena run payroll terbit. Dipanggil di dalam
  transaksi publish `Hris.Payroll`; notifikasi pemohon ikut.
  """
  def mark_paid_via_payroll!(%Claim{} = claim, run, actor) do
    {:ok, updated} =
      update_claim(claim, %{
        status: "cair",
        paid_on: run.payday_date,
        paid_by_id: actor && actor.id,
        paid_payroll_run_id: run.id
      })

    :ok =
      insert_history(
        updated,
        "cair_payroll",
        claim.status,
        "cair",
        "Run payroll gajian #{Date.to_iso8601(run.payday_date)} terbit",
        actor
      )

    _ = Events.reimbursement_paid(updated, actor && actor.id)
    updated
  end

  ## Panel + menu

  @doc "Panel dashboard: hitungan saja, tanpa nominal per orang."
  def dashboard_panel do
    %{
      waiting_supervisor: count_status("menunggu_atasan"),
      waiting_hr: count_status("menunggu_hr"),
      unpaid: count_status("disetujui"),
      unpaid_payroll:
        Repo.aggregate(
          from(c in Claim, where: c.status == "disetujui" and c.payout_method == "payroll"),
          :count
        ),
      unpaid_transfer:
        Repo.aggregate(
          from(c in Claim,
            where: c.status == "disetujui" and c.payout_method == "transfer_manual"
          ),
          :count
        )
    }
  end

  defp count_status(status) do
    Repo.aggregate(from(c in Claim, where: c.status == ^status), :count)
  end

  @doc "Flag menu layout: karyawan terhubung + punya bawahan langsung."
  def menu_flags(%User{} = user) do
    employee = Repo.get_by(Employee, user_id: user.id)

    %{
      employee: not is_nil(employee),
      atasan:
        employee != nil and
          Repo.exists?(from e in Employee, where: e.supervisor_id == ^employee.id)
    }
  end

  def menu_flags(_user), do: %{employee: false, atasan: false}

  ## Laporan

  @doc "Klaim rentang tanggal pengeluaran untuk laporan (tanpa keperluan/bukti di dataset)."
  def list_for_report(%Date{} = from, %Date{} = to, opts \\ []) do
    query =
      from c in Claim,
        where: c.expense_date >= ^from and c.expense_date <= ^to,
        order_by: [asc: c.expense_date, asc: c.id],
        preload: [:employee]

    query =
      case Keyword.get(opts, :status) do
        status when status in [nil, ""] -> query
        status -> where(query, [c], c.status == ^status)
      end

    query =
      case Keyword.get(opts, :category_id) do
        id when id in [nil, ""] -> query
        id -> where(query, [c], c.category_id == ^parse_id(id))
      end

    Repo.all(query)
  end

  ## Helper

  defp update_claim(claim, attrs) do
    claim |> Claim.changeset(attrs) |> Repo.update()
  end

  defp insert_history(claim, event, from_status, to_status, reason, actor) do
    case %ClaimHistory{}
         |> ClaimHistory.changeset(%{
           claim_id: claim.id,
           event: event,
           from_status: from_status,
           to_status: to_status,
           reason: reason,
           actor_id: actor && actor.id
         })
         |> Repo.insert() do
      {:ok, _history} -> :ok
      {:error, changeset} -> {:error, changeset}
    end
  end

  defp ensure_reason(reason) do
    if is_binary(reason) and String.trim(reason) != "",
      do: :ok,
      else: {:error, :rejection_reason_required}
  end

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {int, ""} -> int
      _other -> nil
    end
  end

  defp parse_id(_id), do: nil

  defp stringify_keys(attrs) when is_map(attrs) do
    Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
  end

  defp stringify_keys(_attrs), do: %{}
end
