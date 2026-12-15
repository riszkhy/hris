defmodule Hris.Employees.Import do
  @moduledoc """
  Impor karyawan dari CSV (Sprint 8 — persiapan migrasi Excel).

  Hanya CSV yang diterima (tidak ada library xlsx): file Excel disimpan
  ulang lewat "Save As -> CSV UTF-8" lalu diunggah di `/hr/impor-karyawan`.

  ## Format

  Header (urutan bebas, kolom opsional boleh tidak ada sama sekali;
  kolom tak dikenal atau header ganda = file ditolak seluruhnya):

      employee_code,name,department,position,status,hire_date,probation_until,contract_until,supervisor_code,email

  Wajib per baris: `employee_code`, `name`, `status`, `hire_date`.
  `status` salah satu `tetap` / `kontrak` / `harian` (tidak peka huruf
  besar/kecil, spasi di tepi diabaikan). Tanggal diterima dalam format
  ISO `yyyy-mm-dd` atau `dd/mm/yyyy`. Parser CSV menangani field
  berkuotasi (termasuk koma dan baris baru di dalam kuotasi), kuotasi
  ganda `""`, akhir baris CRLF/LF, dan BOM UTF-8 dari Excel.

  ## Semantik

  - `preview/1` (dry-run) tidak menulis apa pun ke database: ia
    melaporkan baris valid, baris duplikat (kode sudah ada di database
    atau muncul lebih dari sekali di file), error per baris, dan
    peringatan per baris.
  - `import/2` memproses baris valid satu per satu; baris gagal tidak
    membatalkan baris lain dan dilaporkan di hasil. Menjalankan ulang
    file yang sama aman: pilih mode duplikat `:skip` (baris duplikat
    dilewati, data lama tidak diubah) atau `:update` (baris duplikat
    memperbarui karyawan berkode sama). Duplikat di dalam file yang
    sama diperlakukan sama: kemunculan pertama diproses, berikutnya
    dilewati/dipakai memperbarui sesuai mode.
  - Mode `:update`: `name`, `status`, `hire_date` selalu ditimpa dari
    CSV. Kolom opsional yang kosong TIDAK menghapus data lama
    (departemen/jabatan/atasan/akun login/probation/kontrak lama
    dipertahankan), kecuali bila status baru membuat
    `probation_until`/`contract_until` lama tidak sah — yang tidak sah
    itu dikosongkan. Kolom opsional yang terisi menimpa nilai lama.
  - `department` / `position` dibuat otomatis berdasarkan nama bila
    belum ada (pencocokan nama tidak peka huruf besar/kecil). Jabatan
    baru dikaitkan ke departemen pada baris itu; jabatan bernama sama
    di departemen lain adalah jabatan terpisah. Jabatan tanpa
    departemen dibuat tanpa departemen.
  - `supervisor_code` diselesaikan pada pass kedua setelah semua baris
    diproses, jadi atasan boleh berada di baris sesudah bawahannya
    atau sudah ada di database. Kode atasan yang tidak ditemukan (atau
    baris atasannya gagal diimpor) adalah PERINGATAN, bukan kegagalan:
    karyawan tetap diimpor tanpa atasan. Atasan = diri sendiri adalah
    error baris.
  - `email` opsional dan hanya untuk mengaitkan akun login yang SUDAH
    ada: bila akun dengan email itu ada dan belum terhubung ke karyawan
    lain, akun dikaitkan. Bila tidak ada akun, format email tidak
    valid, atau akun sudah terhubung ke karyawan lain, itu PERINGATAN
    (karyawan tetap diimpor tanpa kaitan baru). Impor tidak pernah
    membuat akun login atau password.
  - Validasi karyawan memakai `Hris.Employees.Employee.changeset/2`
    yang sama dengan UI (probation hanya calon Tetap/PKWTT,
    `contract_until` hanya Kontrak, kode unik, dst.).
  """

  import Ecto.Query, warn: false

  alias Hris.Accounts.User
  alias Hris.Employees.{Department, Employee, Position}
  alias Hris.Repo

  @headers ~w(employee_code name department position status hire_date
              probation_until contract_until supervisor_code email)
  @required_headers ~w(employee_code name status hire_date)
  @statuses Employee.statuses()

  @doc "Kolom CSV yang dikenal, sesuai urutan template."
  def headers, do: @headers

  @doc """
  Isi template CSV yang diunduh HR: hanya baris header.

  Sengaja tanpa baris contoh supaya tidak ada data contoh yang ikut
  terimpor; contoh pengisian ditampilkan sebagai teks di UI dan docs.
  """
  def template_csv, do: Enum.join(@headers, ",") <> "\r\n"

  @doc """
  Parse CSV mentah menjadi daftar record.

  Mengembalikan `{:ok, [%{row_number: n, values: [String.t()]}]}` dengan
  `row_number` = nomor baris fisik awal record di file (header = 1),
  atau `{:error, pesan}` bila kuotasi tidak tertutup. Fungsi murni,
  tanpa akses database.
  """
  def parse_csv(content) when is_binary(content) do
    content
    |> strip_bom()
    |> parse_records()
  end

  @doc """
  Dry-run: nilai setiap baris tanpa menulis ke database.

  Mengembalikan `{:ok, report}` atau `{:error, [pesan]}` bila file
  tidak bisa dibaca sama sekali (header salah, kuotasi rusak, kosong).
  Report berisi `rows` (penilaian per baris: `:valid` / `:duplicate` /
  `:error`, beserta `errors`, `warnings`, `notes`) dan ringkasan
  hitungan.
  """
  def preview(content) when is_binary(content) do
    with {:ok, records} <- parse_csv(content),
         {:ok, headers, data_records} <- split_header(records) do
      {:ok, assess(headers, data_records)}
    end
  end

  @doc """
  Impor sungguhan. `duplicate_mode` adalah `:skip` atau `:update`
  (string `"skip"`/`"update"` juga diterima).

  Mengembalikan `{:ok, result}` dengan hitungan
  `created`/`updated`/`skipped`/`failed` dan `rows` hasil per baris,
  atau `{:error, [pesan]}` bila file tidak bisa dibaca sama sekali.
  """
  def import(content, duplicate_mode) when is_binary(content) do
    mode = normalize_mode(duplicate_mode)

    with {:ok, report} <- preview(content) do
      outcomes =
        report.rows
        |> Enum.map(&process_row(&1, mode))
        |> resolve_supervisors()

      {:ok,
       %{
         created: count_outcome(outcomes, :created),
         updated: count_outcome(outcomes, :updated),
         skipped: count_outcome(outcomes, :skipped),
         failed: count_outcome(outcomes, :failed),
         rows: Enum.map(outcomes, &public_outcome/1)
       }}
    end
  end

  defp normalize_mode(mode) when mode in [:skip, "skip"], do: :skip
  defp normalize_mode(mode) when mode in [:update, "update"], do: :update

  defp normalize_mode(other),
    do: raise(ArgumentError, "mode duplikat tidak dikenal: #{inspect(other)}")

  defp count_outcome(outcomes, outcome),
    do: Enum.count(outcomes, &(&1.outcome == outcome))

  defp public_outcome(outcome) do
    Map.take(outcome, [:row_number, :employee_code, :name, :outcome, :errors, :warnings])
  end

  ## Penilaian baris (dry-run)

  defp assess(headers, data_records) do
    context = load_context()

    file_codes =
      data_records
      |> Enum.map(&field(&1, headers, "employee_code"))
      |> Enum.reject(&(&1 in [nil, ""]))

    context =
      Map.merge(context, %{
        file_codes: MapSet.new(file_codes),
        seen_codes: MapSet.new(),
        seen_emails: MapSet.new()
      })

    {rows, _context} =
      Enum.map_reduce(data_records, context, fn record, ctx ->
        row = assess_row(record, headers, ctx)

        ctx = %{
          ctx
          | seen_codes: maybe_put(ctx.seen_codes, row.employee_code),
            seen_emails: maybe_put(ctx.seen_emails, row.email && String.downcase(row.email))
        }

        {row, ctx}
      end)

    %{
      total: length(rows),
      valid_count: Enum.count(rows, &(&1.status in [:valid, :duplicate])),
      new_count: Enum.count(rows, &(&1.status == :valid)),
      duplicate_count: Enum.count(rows, &(&1.status == :duplicate)),
      error_count: Enum.count(rows, &(&1.status == :error)),
      warning_count: Enum.count(rows, &(&1.warnings != [])),
      rows: rows
    }
  end

  defp maybe_put(set, nil), do: set
  defp maybe_put(set, ""), do: set
  defp maybe_put(set, value), do: MapSet.put(set, value)

  defp load_context do
    employees = Repo.all(Employee)
    departments = Repo.all(Department)
    positions = Repo.all(Position)
    users = Repo.all(User)

    %{
      employees_by_code: Map.new(employees, &{&1.employee_code, &1}),
      employee_by_user_id: employees |> Enum.filter(& &1.user_id) |> Map.new(&{&1.user_id, &1}),
      departments_by_name: Map.new(departments, &{String.downcase(&1.name), &1}),
      positions: positions,
      users_by_email: Map.new(users, &{String.downcase(&1.email), &1})
    }
  end

  defp assess_row(record, headers, ctx) do
    base = %{
      row_number: record.row_number,
      employee_code: nil,
      name: nil,
      status: :error,
      errors: [],
      warnings: [],
      notes: [],
      attrs: %{},
      department_name: nil,
      position_name: nil,
      supervisor_code: nil,
      email: nil,
      duplicate?: false
    }

    if length(record.values) > length(headers) do
      %{
        base
        | errors: [
            "jumlah kolom #{length(record.values)} melebihi jumlah header #{length(headers)}"
          ]
      }
    else
      fields =
        headers
        |> Enum.zip(record.values ++ List.duplicate("", length(headers)))
        |> Map.new(fn {header, value} -> {header, clean(value)} end)

      build_row(base, fields, ctx)
    end
  end

  defp build_row(base, fields, ctx) do
    code = fields["employee_code"]
    name = fields["name"]
    status = fields["status"] && String.downcase(fields["status"])
    email = fields["email"]
    supervisor_code = fields["supervisor_code"]

    {hire_date, hire_error} = parse_date_field(fields["hire_date"], "hire_date", required: true)

    {probation_until, probation_error} =
      parse_date_field(fields["probation_until"], "probation_until", required: false)

    {contract_until, contract_error} =
      parse_date_field(fields["contract_until"], "contract_until", required: false)

    errors =
      []
      |> add_error_if(code in [nil, ""], "employee_code wajib diisi")
      |> add_error_if(name in [nil, ""], "name wajib diisi")
      |> add_error_if(
        status not in @statuses,
        "status harus tetap/kontrak/harian (diterima: #{inspect(fields["status"])})"
      )
      |> add_error(hire_error)
      |> add_error(probation_error)
      |> add_error(contract_error)
      |> add_error_if(
        supervisor_code not in [nil, ""] and supervisor_code == code,
        "supervisor_code tidak boleh kode karyawan itu sendiri"
      )
      |> add_error_if(
        fields["department"] && String.length(fields["department"]) > 100,
        "department maksimal 100 karakter"
      )
      |> add_error_if(
        fields["position"] && String.length(fields["position"]) > 100,
        "position maksimal 100 karakter"
      )

    attrs = %{
      employee_code: code,
      name: name,
      status: status,
      hire_date: hire_date,
      probation_until: probation_until,
      contract_until: contract_until
    }

    # Validasi lanjutan memakai changeset yang sama dengan UI, hanya
    # bila belum ada error dasar supaya pesannya tidak dobel.
    errors =
      if errors == [] do
        changeset = Employee.changeset(%Employee{}, attrs)

        if changeset.valid? do
          errors
        else
          errors ++ changeset_error_messages(changeset)
        end
      else
        errors
      end

    duplicate? =
      code not in [nil, ""] and
        (Map.has_key?(ctx.employees_by_code, code) or MapSet.member?(ctx.seen_codes, code))

    {warnings, notes} =
      row_warnings_and_notes(fields, ctx, code, email, supervisor_code)

    status_label =
      cond do
        errors != [] -> :error
        duplicate? -> :duplicate
        true -> :valid
      end

    %{
      base
      | employee_code: code,
        name: name,
        status: status_label,
        errors: errors,
        warnings: warnings,
        notes: notes,
        attrs: attrs,
        department_name: fields["department"],
        position_name: fields["position"],
        supervisor_code: supervisor_code,
        email: email,
        duplicate?: duplicate?
    }
  end

  defp row_warnings_and_notes(fields, ctx, code, email, supervisor_code) do
    warnings = []
    notes = []

    warnings =
      cond do
        supervisor_code in [nil, ""] ->
          warnings

        Map.has_key?(ctx.employees_by_code, supervisor_code) ->
          warnings

        MapSet.member?(ctx.file_codes, supervisor_code) ->
          warnings

        true ->
          warnings ++
            [
              "supervisor_code #{supervisor_code} tidak ditemukan di database maupun file; " <>
                "karyawan diimpor tanpa atasan"
            ]
      end

    warnings = warnings ++ email_warnings(email, ctx, code)

    notes =
      if fields["department"] not in [nil, ""] and
           not Map.has_key?(ctx.departments_by_name, String.downcase(fields["department"])) do
        notes ++ ["departemen baru akan dibuat: #{fields["department"]}"]
      else
        notes
      end

    notes =
      if fields["position"] not in [nil, ""] and
           not position_known?(ctx, fields["position"], fields["department"]) do
        notes ++ ["jabatan baru akan dibuat: #{fields["position"]}"]
      else
        notes
      end

    {warnings, notes}
  end

  defp position_known?(ctx, position_name, department_name) do
    department =
      department_name && Map.get(ctx.departments_by_name, String.downcase(department_name))

    Enum.any?(ctx.positions, fn position ->
      String.downcase(position.name) == String.downcase(position_name) and
        position.department_id == (department && department.id)
    end)
  end

  defp email_warnings(email, _ctx, _code) when email in [nil, ""], do: []

  defp email_warnings(email, ctx, code) do
    cond do
      not valid_email_format?(email) ->
        ["email #{email} formatnya tidak valid; akun login tidak dikaitkan"]

      MapSet.member?(ctx.seen_emails, String.downcase(email)) ->
        ["email #{email} muncul lebih dari sekali di file; hanya baris pertama yang dikaitkan"]

      true ->
        case Map.get(ctx.users_by_email, String.downcase(email)) do
          nil ->
            ["tidak ada akun login dengan email #{email}; karyawan diimpor tanpa akun"]

          user ->
            case Map.get(ctx.employee_by_user_id, user.id) do
              nil -> []
              %{employee_code: ^code} -> []
              other -> ["akun #{email} sudah terhubung ke karyawan #{other.employee_code}"]
            end
        end
    end
  end

  defp valid_email_format?(email), do: Regex.match?(~r/^[^@,;\s]+@[^@,;\s]+$/, email)

  defp add_error(errors, nil), do: errors
  defp add_error(errors, message), do: errors ++ [message]

  defp add_error_if(errors, condition, message) do
    if condition, do: errors ++ [message], else: errors
  end

  # Tanggal diterima ISO yyyy-mm-dd atau dd/mm/yyyy.
  defp parse_date_field(value, _field, required: false) when value in [nil, ""],
    do: {nil, nil}

  defp parse_date_field(value, field, required: true) when value in [nil, ""],
    do: {nil, "#{field} wajib diisi"}

  defp parse_date_field(value, field, _opts) do
    case parse_date(value) do
      {:ok, date} ->
        {date, nil}

      :error ->
        {nil, "#{field} tidak valid: #{inspect(value)} (pakai yyyy-mm-dd atau dd/mm/yyyy)"}
    end
  end

  defp parse_date(value) do
    result =
      cond do
        Regex.match?(~r/^\d{4}-\d{2}-\d{2}$/, value) ->
          Date.from_iso8601(value)

        match = Regex.run(~r/^(\d{1,2})\/(\d{1,2})\/(\d{4})$/, value) ->
          [_, day, month, year] = match

          Date.new(
            String.to_integer(year),
            String.to_integer(month),
            String.to_integer(day)
          )

        true ->
          :error
      end

    case result do
      {:ok, date} -> {:ok, date}
      _ -> :error
    end
  end

  defp field(record, headers, header) do
    case Enum.find_index(headers, &(&1 == header)) do
      nil -> nil
      index -> record.values |> Enum.at(index, "") |> clean()
    end
  end

  defp clean(nil), do: nil

  defp clean(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  ## Eksekusi impor

  defp process_row(%{status: :error} = row, _mode) do
    outcome(row, :failed, row.errors, row.warnings)
  end

  defp process_row(row, mode) do
    existing = Repo.get_by(Employee, employee_code: row.employee_code)

    if existing && mode == :skip do
      outcome(row, :skipped, [], row.warnings)
    else
      do_import_row(row, existing)
    end
  end

  defp do_import_row(row, existing) do
    department = resolve_department(row.department_name)
    position = resolve_position(row.position_name, department)
    {user_id, email_warnings} = resolve_user_id(row, existing)

    attrs = %{
      employee_code: row.attrs.employee_code,
      name: row.attrs.name,
      status: row.attrs.status,
      hire_date: row.attrs.hire_date,
      probation_until:
        keep_or_clear(row.attrs.probation_until, existing, :probation_until, row.attrs.status),
      contract_until:
        keep_or_clear(row.attrs.contract_until, existing, :contract_until, row.attrs.status),
      department_id: (department && department.id) || (existing && existing.department_id),
      position_id: (position && position.id) || (existing && existing.position_id),
      supervisor_id: existing && existing.supervisor_id,
      user_id: user_id
    }

    result =
      (existing || %Employee{})
      |> Employee.changeset(attrs)
      |> then(fn changeset ->
        if existing, do: Repo.update(changeset), else: Repo.insert(changeset)
      end)

    case result do
      {:ok, employee} ->
        outcome_kind = if existing, do: :updated, else: :created

        row
        |> outcome(outcome_kind, [], Enum.uniq(row.warnings ++ email_warnings))
        |> Map.put(:employee_id, employee.id)

      {:error, changeset} ->
        outcome(row, :failed, changeset_error_messages(changeset), row.warnings)
    end
  end

  # Kolom opsional kosong pada update mempertahankan nilai lama, kecuali
  # status baru membuatnya tidak sah (probation hanya tetap,
  # contract_until hanya kontrak) — yang tidak sah dikosongkan.
  defp keep_or_clear(new_value, _existing, _field, _status) when not is_nil(new_value),
    do: new_value

  defp keep_or_clear(nil, nil, _field, _status), do: nil

  defp keep_or_clear(nil, existing, :probation_until, status) do
    if status == "tetap", do: existing.probation_until, else: nil
  end

  defp keep_or_clear(nil, existing, :contract_until, status) do
    if status == "kontrak", do: existing.contract_until, else: nil
  end

  defp resolve_department(nil), do: nil

  defp resolve_department(name) do
    Repo.one(from d in Department, where: fragment("lower(?) = lower(?)", d.name, ^name)) ||
      insert_department(name)
  end

  defp insert_department(name) do
    case %Department{} |> Department.changeset(%{name: name}) |> Repo.insert() do
      {:ok, department} -> department
      {:error, _} -> Repo.get_by(Department, name: name)
    end
  end

  defp resolve_position(nil, _department), do: nil

  defp resolve_position(name, department) do
    department_id = department && department.id

    query =
      from p in Position,
        where: fragment("lower(?) = lower(?)", p.name, ^name),
        order_by: [asc: p.id]

    query =
      if department_id do
        where(query, [p], p.department_id == ^department_id)
      else
        where(query, [p], is_nil(p.department_id))
      end

    Repo.one(query) || insert_position(name, department_id)
  end

  defp insert_position(name, department_id) do
    case %Position{}
         |> Position.changeset(%{name: name, department_id: department_id})
         |> Repo.insert() do
      {:ok, position} -> position
      {:error, _} -> nil
    end
  end

  defp resolve_user_id(row, existing) do
    cond do
      row.email in [nil, ""] ->
        {existing && existing.user_id, []}

      not valid_email_format?(row.email) ->
        {existing && existing.user_id, []}

      true ->
        user =
          Repo.one(from u in User, where: fragment("lower(?) = lower(?)", u.email, ^row.email))

        cond do
          is_nil(user) ->
            {existing && existing.user_id, []}

          true ->
            linked = Repo.get_by(Employee, user_id: user.id)

            cond do
              is_nil(linked) -> {user.id, []}
              existing && linked.id == existing.id -> {user.id, []}
              true -> {existing && existing.user_id, []}
            end
        end
    end
  end

  # Pass kedua: atasan boleh di baris sesudah bawahan. Hanya baris yang
  # benar-benar dibuat/diperbarui yang diubah atasannya; baris yang
  # dilewati (skip) tidak disentuh sama sekali.
  defp resolve_supervisors(outcomes) do
    Enum.map(outcomes, fn outcome ->
      if outcome.outcome in [:created, :updated] && outcome.supervisor_code do
        supervisor = Repo.get_by(Employee, employee_code: outcome.supervisor_code)
        employee = Repo.get(Employee, outcome.employee_id)

        cond do
          is_nil(supervisor) ->
            add_outcome_warning(
              outcome,
              "supervisor_code #{outcome.supervisor_code} tidak ditemukan; atasan tidak diubah"
            )

          supervisor.id == employee.id ->
            add_outcome_warning(outcome, "atasan tidak boleh diri sendiri; atasan tidak diubah")

          employee.supervisor_id == supervisor.id ->
            outcome

          true ->
            case employee
                 |> Employee.changeset(%{supervisor_id: supervisor.id})
                 |> Repo.update() do
              {:ok, _} ->
                outcome

              {:error, changeset} ->
                add_outcome_warning(
                  outcome,
                  "gagal menetapkan atasan: #{Enum.join(changeset_error_messages(changeset), "; ")}"
                )
            end
        end
      else
        outcome
      end
    end)
  end

  defp add_outcome_warning(outcome, warning) do
    if warning in outcome.warnings do
      outcome
    else
      %{outcome | warnings: outcome.warnings ++ [warning]}
    end
  end

  defp outcome(row, kind, errors, warnings) do
    %{
      row_number: row.row_number,
      employee_code: row.employee_code,
      name: row.name,
      outcome: kind,
      errors: errors,
      warnings: warnings,
      supervisor_code: row.supervisor_code,
      employee_id: nil
    }
  end

  defp changeset_error_messages(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.flat_map(fn {field, messages} ->
      Enum.map(messages, &"#{field}: #{&1}")
    end)
  end

  ## Header

  defp split_header([]), do: {:error, ["file kosong"]}

  defp split_header([header_record | data_records]) do
    headers =
      Enum.map(header_record.values, fn value ->
        value |> String.trim() |> String.downcase()
      end)

    cond do
      Enum.all?(headers, &(&1 == "")) ->
        {:error, ["baris header kosong"]}

      true ->
        unknown = headers -- @headers
        missing = @required_headers -- headers
        duplicates = headers -- Enum.uniq(headers)

        errors =
          []
          |> add_error_if(
            unknown != [],
            "kolom tidak dikenal: #{Enum.join(Enum.uniq(unknown), ", ")} " <>
              "(kolom yang dikenal: #{Enum.join(@headers, ", ")})"
          )
          |> add_error_if(
            missing != [],
            "kolom wajib tidak ada di header: #{Enum.join(missing, ", ")}"
          )
          |> add_error_if(
            duplicates != [],
            "header ganda: #{Enum.join(Enum.uniq(duplicates), ", ")}"
          )

        if errors == [] do
          data_records =
            Enum.reject(data_records, fn record ->
              Enum.all?(record.values, &(String.trim(&1) == ""))
            end)

          {:ok, headers, data_records}
        else
          {:error, errors}
        end
    end
  end

  ## Parser CSV (tangan, tanpa dependensi baru)

  defp strip_bom(<<0xEF, 0xBB, 0xBF, rest::binary>>), do: rest
  defp strip_bom(content), do: content

  # State machine per byte; byte UTF-8 multibyte lolos apa adanya karena
  # pemisah CSV semuanya ASCII. `line` = baris fisik saat ini,
  # `record_line` = baris fisik awal record yang sedang dibangun.
  defp parse_records(content) do
    state = %{
      records: [],
      fields: [],
      field: [],
      in_quotes: false,
      field_started: false,
      line: 1,
      record_line: 1
    }

    case consume(content, state) do
      {:ok, state} -> {:ok, Enum.reverse(state.records)}
      {:error, _} = error -> error
    end
  end

  defp consume(<<>>, %{in_quotes: true}) do
    {:error, ["kuotasi tidak tertutup (file CSV rusak)"]}
  end

  defp consume(<<>>, state) do
    {:ok, finish_record(state)}
  end

  # Di dalam kuotasi: "" adalah kuotasi literal, " menutup field.
  defp consume(<<"\"\"", rest::binary>>, %{in_quotes: true} = state) do
    consume(rest, %{state | field: [state.field, ?"]})
  end

  defp consume(<<"\"", rest::binary>>, %{in_quotes: true} = state) do
    consume(rest, %{state | in_quotes: false})
  end

  defp consume(<<"\n", rest::binary>>, %{in_quotes: true} = state) do
    consume(rest, %{state | field: [state.field, ?\n], line: state.line + 1})
  end

  defp consume(<<byte, rest::binary>>, %{in_quotes: true} = state) do
    consume(rest, %{state | field: [state.field, byte]})
  end

  # Di luar kuotasi.
  defp consume(<<"\"", rest::binary>>, %{field_started: false} = state) do
    consume(rest, %{state | in_quotes: true, field_started: true})
  end

  defp consume(<<",", rest::binary>>, state) do
    consume(rest, finish_field(state))
  end

  defp consume(<<"\r\n", rest::binary>>, state) do
    consume(rest, state |> finish_record() |> next_line())
  end

  defp consume(<<"\n", rest::binary>>, state) do
    consume(rest, state |> finish_record() |> next_line())
  end

  defp consume(<<"\r", rest::binary>>, state) do
    consume(rest, state |> finish_record() |> next_line())
  end

  defp consume(<<byte, rest::binary>>, state) do
    consume(rest, %{state | field: [state.field, byte], field_started: true})
  end

  defp next_line(state) do
    line = state.line + 1
    %{state | line: line, record_line: line}
  end

  defp finish_field(state) do
    value = state.field |> IO.iodata_to_binary()
    %{state | fields: [value | state.fields], field: [], field_started: false}
  end

  defp finish_record(state) do
    state = finish_field(state)
    values = Enum.reverse(state.fields)

    # Record kosong di akhir file (newline terakhir) tidak dihitung.
    if values == [""] and state.records != [] do
      %{state | fields: []}
    else
      record = %{row_number: state.record_line, values: values}
      %{state | records: [record | state.records], fields: []}
    end
  end
end
