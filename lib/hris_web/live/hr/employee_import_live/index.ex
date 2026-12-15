defmodule HrisWeb.Hr.EmployeeImportLive.Index do
  @moduledoc """
  Impor karyawan dari CSV (Sprint 8 — persiapan migrasi Excel).

  HR saja (live_session `:require_hr`, server-side). Alur: unduh
  template -> unggah CSV -> pratinjau dry-run (tidak menulis database)
  -> pilih penanganan duplikat (lewati/perbarui) -> konfirmasi impor
  -> laporan hasil per baris. Semantik lengkap ada di
  `Hris.Employees.Import`.
  """
  use HrisWeb, :live_view

  alias Hris.Employees.Import

  @max_file_size 5_000_000

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Impor Karyawan")
     |> assign(:csv_content, nil)
     |> assign(:file_name, nil)
     |> assign(:preview, nil)
     |> assign(:preview_errors, [])
     |> assign(:duplicate_mode, "skip")
     |> assign(:result, nil)
     |> allow_upload(:csv,
       accept: ~w(.csv),
       max_entries: 1,
       max_file_size: @max_file_size
     )}
  end

  @impl true
  def handle_event("validate", _params, socket) do
    {:noreply, socket}
  end

  def handle_event("preview", _params, socket) do
    case consume_uploaded_entries(socket, :csv, fn %{path: path}, entry ->
           {:ok, {entry.client_name, File.read!(path)}}
         end) do
      [{file_name, content}] ->
        socket =
          socket
          |> assign(:csv_content, content)
          |> assign(:file_name, file_name)
          |> assign(:result, nil)

        case Import.preview(content) do
          {:ok, preview} ->
            {:noreply,
             socket
             |> assign(:preview, preview)
             |> assign(:preview_errors, [])}

          {:error, errors} ->
            {:noreply,
             socket
             |> assign(:preview, nil)
             |> assign(:preview_errors, errors)}
        end

      [] ->
        {:noreply, put_flash(socket, :error, "Pilih file CSV terlebih dahulu.")}
    end
  end

  def handle_event("set_duplicate_mode", %{"duplicate_mode" => mode}, socket)
      when mode in ["skip", "update"] do
    {:noreply, assign(socket, :duplicate_mode, mode)}
  end

  def handle_event("import", _params, socket) do
    cond do
      is_nil(socket.assigns.csv_content) or is_nil(socket.assigns.preview) ->
        {:noreply, put_flash(socket, :error, "Unggah dan pratinjau file CSV terlebih dahulu.")}

      socket.assigns.preview.valid_count == 0 ->
        {:noreply,
         put_flash(socket, :error, "Tidak ada baris valid yang bisa diimpor dari file ini.")}

      true ->
        case Import.import(socket.assigns.csv_content, socket.assigns.duplicate_mode) do
          {:ok, result} ->
            {:noreply,
             socket
             |> assign(:result, result)
             |> put_flash(
               :info,
               "Impor selesai: #{result.created} dibuat, #{result.updated} diperbarui, " <>
                 "#{result.skipped} dilewati, #{result.failed} gagal."
             )}

          {:error, errors} ->
            {:noreply, assign(socket, :preview_errors, errors)}
        end
    end
  end

  def handle_event("reset", _params, socket) do
    {:noreply,
     socket
     |> assign(:csv_content, nil)
     |> assign(:file_name, nil)
     |> assign(:preview, nil)
     |> assign(:preview_errors, [])
     |> assign(:result, nil)}
  end

  defp upload_error_message(:too_large), do: "File terlalu besar (maksimal 5 MB)."
  defp upload_error_message(:not_accepted), do: "Hanya file .csv yang diterima."
  defp upload_error_message(:too_many_files), do: "Unggah satu file saja."
  defp upload_error_message(other), do: "Upload gagal: #{inspect(other)}"

  defp row_status_label(:valid), do: "Baru"
  defp row_status_label(:duplicate), do: "Duplikat"
  defp row_status_label(:error), do: "Error"

  defp outcome_label(:created), do: "Dibuat"
  defp outcome_label(:updated), do: "Diperbarui"
  defp outcome_label(:skipped), do: "Dilewati"
  defp outcome_label(:failed), do: "Gagal"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/impor-karyawan">
      <.header>
        Impor Karyawan
        <:subtitle>
          Sprint 8 — migrasi data karyawan dari Excel lewat CSV. Hanya HR.
        </:subtitle>
        <:actions>
          <a href={~p"/hr/impor-karyawan/template"} class="btn" id="download-template">
            Unduh Template CSV
          </a>
        </:actions>
      </.header>

      <section class="space-y-2 text-sm" id="import-instructions">
        <p>
          File Excel disimpan ulang dulu lewat <strong>Save As → CSV UTF-8</strong>,
          lalu file <code>.csv</code> itu yang diunggah di sini (file .xlsx tidak diterima).
          Template hanya berisi baris header — contoh pengisian (data contoh, jangan diimpor
          apa adanya):
        </p>
        <pre
          phx-no-curly-interpolation
          class="overflow-x-auto rounded bg-base-200 p-3 text-xs"
        >employee_code,name,department,position,status,hire_date,probation_until,contract_until,supervisor_code,email
    CONTOH-001,Nama Contoh,Produksi,Operator,tetap,2026-01-05,2026-04-05,,CONTOH-002,contoh@perusahaan.id
    CONTOH-002,Atasan Contoh,Produksi,Supervisor,kontrak,2025-06-01,,2026-05-31,,</pre>
        <ul class="list-disc space-y-1 ps-5">
          <li>
            Wajib: <code>employee_code</code>, <code>name</code>, <code>status</code>
            (tetap/kontrak/harian), <code>hire_date</code>. Tanggal format <code>yyyy-mm-dd</code>
            atau <code>dd/mm/yyyy</code>.
          </li>
          <li>Departemen/jabatan yang belum ada dibuat otomatis dari namanya.</li>
          <li>
            <code>supervisor_code</code> boleh menunjuk baris di bawahnya; kode atasan yang
            tidak ditemukan jadi peringatan, karyawan tetap diimpor tanpa atasan.
          </li>
          <li>
            <code>email</code> hanya mengaitkan akun login yang sudah ada; tanpa akun yang
            cocok jadi peringatan, bukan kegagalan. Impor tidak membuat akun/password.
          </li>
          <li>
            Pratinjau adalah dry-run: tidak ada data yang ditulis sebelum tombol impor ditekan.
          </li>
        </ul>
      </section>

      <.form
        for={%{}}
        as={:import}
        id="import-upload-form"
        phx-change="validate"
        phx-submit="preview"
      >
        <div class="flex flex-wrap items-end gap-3">
          <div>
            <label class="label" for={@uploads.csv.ref}>File CSV karyawan</label>
            <.live_file_input upload={@uploads.csv} class="file-input" />
          </div>
          <.button variant="primary" phx-disable-with="Memeriksa...">Pratinjau (Dry-Run)</.button>
          <button
            :if={@preview || @result}
            type="button"
            class="btn btn-ghost"
            phx-click="reset"
            id="import-reset"
          >
            Mulai Ulang
          </button>
        </div>
        <p :for={entry <- @uploads.csv.entries} class="text-sm">
          {entry.client_name}
          <span :for={err <- upload_errors(@uploads.csv, entry)} class="text-error">
            {upload_error_message(err)}
          </span>
        </p>
        <p :for={err <- upload_errors(@uploads.csv)} class="text-sm text-error">
          {upload_error_message(err)}
        </p>
      </.form>

      <div :if={@preview_errors != []} id="preview-errors" class="alert alert-error">
        <div>
          <p class="font-semibold">File tidak bisa dibaca:</p>
          <ul class="list-disc ps-5">
            <li :for={error <- @preview_errors}>{error}</li>
          </ul>
        </div>
      </div>

      <section :if={@preview} id="import-preview" class="space-y-3">
        <h2 class="text-lg font-semibold">
          Pratinjau {@file_name} (dry-run, belum ada yang disimpan)
        </h2>
        <p id="preview-summary" class="text-sm">
          Total {@preview.total} baris: {@preview.new_count} baru, {@preview.duplicate_count} duplikat, {@preview.error_count} error, {@preview.warning_count} baris berperingatan.
        </p>

        <div class="overflow-x-auto">
          <table class="table table-sm" id="preview-rows">
            <thead>
              <tr>
                <th>Baris</th>
                <th>Kode</th>
                <th>Nama</th>
                <th>Status baris</th>
                <th>Catatan</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @preview.rows} id={"preview-row-#{row.row_number}"}>
                <td>{row.row_number}</td>
                <td>{row.employee_code || "-"}</td>
                <td>{row.name || "-"}</td>
                <td>{row_status_label(row.status)}</td>
                <td>
                  <ul class="list-disc ps-4">
                    <li :for={error <- row.errors} class="text-error">{error}</li>
                    <li :for={warning <- row.warnings} class="text-warning">{warning}</li>
                    <li :for={note <- row.notes}>{note}</li>
                  </ul>
                </td>
              </tr>
            </tbody>
          </table>
        </div>

        <.form
          for={%{}}
          as={:duplicate}
          id="duplicate-mode-form"
          phx-change="set_duplicate_mode"
        >
          <fieldset>
            <legend class="font-semibold">Baris duplikat (kode sudah ada)</legend>
            <label class="flex items-center gap-2 py-1">
              <input
                type="radio"
                name="duplicate_mode"
                value="skip"
                checked={@duplicate_mode == "skip"}
                class="radio"
              /> Lewati — data karyawan lama tidak diubah
            </label>
            <label class="flex items-center gap-2 py-1">
              <input
                type="radio"
                name="duplicate_mode"
                value="update"
                checked={@duplicate_mode == "update"}
                class="radio"
              />
              Perbarui — timpa data karyawan berkode sama (kolom opsional kosong tidak menghapus data lama)
            </label>
          </fieldset>
        </.form>

        <button
          type="button"
          class="btn btn-primary"
          id="confirm-import"
          phx-click="import"
          phx-disable-with="Mengimpor..."
          data-confirm="Impor baris valid sekarang? Baris error tidak diimpor."
        >
          Impor Sekarang
        </button>
      </section>

      <section :if={@result} id="import-result" class="space-y-3">
        <h2 class="text-lg font-semibold">Hasil impor</h2>
        <p id="result-summary" class="text-sm">
          {@result.created} dibuat, {@result.updated} diperbarui, {@result.skipped} dilewati, {@result.failed} gagal.
        </p>
        <div class="overflow-x-auto">
          <table class="table table-sm" id="result-rows">
            <thead>
              <tr>
                <th>Baris</th>
                <th>Kode</th>
                <th>Nama</th>
                <th>Hasil</th>
                <th>Catatan</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @result.rows} id={"result-row-#{row.row_number}"}>
                <td>{row.row_number}</td>
                <td>{row.employee_code || "-"}</td>
                <td>{row.name || "-"}</td>
                <td>{outcome_label(row.outcome)}</td>
                <td>
                  <ul class="list-disc ps-4">
                    <li :for={error <- row.errors} class="text-error">{error}</li>
                    <li :for={warning <- row.warnings} class="text-warning">{warning}</li>
                  </ul>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <.link navigate={~p"/hr/karyawan"} class="btn">Lihat Data Karyawan</.link>
      </section>
    </Layouts.app>
    """
  end
end
