defmodule HrisWeb.Hr.EmployeeDocumentLive.Index do
  @moduledoc """
  Dokumen karyawan per karyawan untuk HR (FR-11 Sprint 13):
  `/hr/karyawan/:id/dokumen`, live_session `documents.view` atau
  `documents.manage`. Daftar per jenis + seri versi, kelengkapan
  wajib, upload/ganti/hapus hanya `documents.manage` (tanpa itu
  halaman murni baca), banner + blokir upload produksi bila storage
  belum S3. Karyawan nonaktif tetap bisa dibuka (arsip dipertahankan).
  """
  use HrisWeb, :live_view

  import HrisWeb.DocumentComponents

  alias Hris.Documents
  alias Hris.Employees
  alias Hris.Employees.Employee

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Integer.parse(id) do
      {employee_id, ""} ->
        employee = Employees.get_employee!(employee_id)
        user = socket.assigns.current_scope.user

        {:ok,
         socket
         |> assign(:page_title, "Dokumen #{employee.name}")
         |> assign(:employee, employee)
         |> assign(:can_manage, Documents.can_manage?(user))
         |> assign(:today, Hris.Attendance.jakarta_today())
         |> assign(:replace_target, nil)
         |> assign(:delete_target, nil)
         |> assign_upload_form()
         |> assign_replace_form()
         |> allow_upload(:document_file,
           accept: ~w(.jpg .jpeg .png .webp .pdf),
           max_entries: 1,
           max_file_size: Documents.max_bytes()
         )
         |> allow_upload(:replace_file,
           accept: ~w(.jpg .jpeg .png .webp .pdf),
           max_entries: 1,
           max_file_size: Documents.max_bytes()
         )
         |> load_documents()}

      _invalid ->
        {:ok,
         socket
         |> put_flash(:error, "Karyawan tidak ditemukan.")
         |> redirect(to: ~p"/hr/karyawan")}
    end
  end

  defp load_documents(socket) do
    employee = socket.assigns.employee

    socket
    |> assign(:completeness, Documents.completeness(employee))
    |> assign(
      :groups,
      employee.id |> Documents.list_for_employee() |> Documents.group_series()
    )
  end

  defp assign_upload_form(socket, params \\ %{}) do
    defaults = %{"kind" => "ktp", "title" => "", "expires_on" => "", "note" => ""}
    assign(socket, :upload_form, to_form(Map.merge(defaults, params), as: :document))
  end

  defp assign_replace_form(socket, params \\ %{}) do
    defaults = %{"title" => "", "expires_on" => "", "note" => ""}
    assign(socket, :replace_form, to_form(Map.merge(defaults, params), as: :replace_document))
  end

  ## Upload dokumen baru

  @impl true
  def handle_event("validate_upload", %{"document" => params}, socket) do
    {:noreply, assign_upload_form(socket, params)}
  end

  def handle_event("upload", %{"document" => params}, socket) do
    user = socket.assigns.current_scope.user

    with {:ok, file, socket} <- consume_file(socket, :document_file) do
      case Documents.upload(user, socket.assigns.employee, params, file) do
        {:ok, document} ->
          {:noreply,
           socket
           |> put_flash(:info, "Dokumen #{Documents.document_label(document)} tersimpan.")
           |> assign_upload_form()
           |> load_documents()}

        {:error, reason} ->
          {:noreply,
           socket
           |> put_flash(:error, error_message(reason))
           |> assign_upload_form(params)}
      end
    else
      {:error, message, socket} ->
        {:noreply, socket |> put_flash(:error, message) |> assign_upload_form(params)}
    end
  end

  ## Ganti versi

  def handle_event("select_replace", %{"id" => id}, socket) do
    document = Documents.get_document(id)

    if document && document.employee_id == socket.assigns.employee.id &&
         is_nil(document.deleted_at) do
      {:noreply,
       socket
       |> assign(:replace_target, document)
       |> assign(:delete_target, nil)
       |> assign_replace_form(%{
         "title" => document.title || "",
         "expires_on" => document.expires_on && Date.to_iso8601(document.expires_on),
         "note" => document.note || ""
       })}
    else
      {:noreply, put_flash(socket, :error, "Dokumen tidak ditemukan.")}
    end
  end

  def handle_event("cancel_replace", _params, socket) do
    {:noreply, socket |> assign(:replace_target, nil) |> assign_replace_form()}
  end

  def handle_event("validate_replace", %{"replace_document" => params}, socket) do
    {:noreply, assign_replace_form(socket, params)}
  end

  def handle_event("replace", %{"replace_document" => params}, socket) do
    user = socket.assigns.current_scope.user
    target = socket.assigns.replace_target

    if is_nil(target) do
      {:noreply, put_flash(socket, :error, "Pilih dokumen yang mau diganti versinya dulu.")}
    else
      with {:ok, file, socket} <- consume_file(socket, :replace_file) do
        case Documents.replace_version(user, target, params, file) do
          {:ok, document} ->
            {:noreply,
             socket
             |> put_flash(
               :info,
               "Versi baru #{Documents.document_label(document)} (v#{document.version}) " <>
                 "sekarang berlaku; versi lama tetap tersimpan."
             )
             |> assign(:replace_target, nil)
             |> assign_replace_form()
             |> load_documents()}

          {:error, reason} ->
            {:noreply,
             socket
             |> put_flash(:error, error_message(reason))
             |> assign_replace_form(params)}
        end
      else
        {:error, message, socket} ->
          {:noreply, socket |> put_flash(:error, message) |> assign_replace_form(params)}
      end
    end
  end

  ## Hapus beralasan

  def handle_event("select_delete", %{"id" => id}, socket) do
    document = Documents.get_document(id)

    if document && document.employee_id == socket.assigns.employee.id &&
         is_nil(document.deleted_at) do
      {:noreply, socket |> assign(:delete_target, document) |> assign(:replace_target, nil)}
    else
      {:noreply, put_flash(socket, :error, "Dokumen tidak ditemukan.")}
    end
  end

  def handle_event("cancel_delete", _params, socket) do
    {:noreply, assign(socket, :delete_target, nil)}
  end

  def handle_event("delete", %{"reason" => reason}, socket) do
    user = socket.assigns.current_scope.user
    target = socket.assigns.delete_target

    if is_nil(target) do
      {:noreply, put_flash(socket, :error, "Pilih dokumen yang mau dihapus dulu.")}
    else
      case Documents.delete(user, target, reason) do
        {:ok, _deleted} ->
          {:noreply,
           socket
           |> put_flash(:info, "Dokumen dihapus dengan alasan tercatat di audit.")
           |> assign(:delete_target, nil)
           |> load_documents()}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, error_message(reason))}
      end
    end
  end

  defp consume_file(socket, upload_name) do
    upload = Map.fetch!(socket.assigns.uploads, upload_name)
    entries = upload.entries

    cond do
      entries == [] ->
        {:ok, nil, socket}

      Enum.any?(entries, &(upload_errors(upload, &1) != [])) ->
        {:error, "Berkas tidak valid: jpg/png/webp atau PDF, maks 10 MB.", socket}

      true ->
        [file] =
          consume_uploaded_entries(socket, upload_name, fn %{path: path}, entry ->
            {:ok,
             %{
               binary: File.read!(path),
               content_type: entry.client_type,
               filename: entry.client_name
             }}
          end)

        {:ok, file, socket}
    end
  end

  defp error_message(:unauthorized),
    do: "Anda tidak memiliki izin mengelola dokumen karyawan (documents.manage)."

  defp error_message(:storage_not_configured),
    do:
      "Penyimpanan dokumen belum terkonfigurasi di produksi, upload diblokir. " <>
        "Hubungi admin untuk memasang secret R2_*."

  defp error_message(:document_file_required), do: "Pilih berkas dokumen terlebih dahulu."

  defp error_message(:document_invalid_type),
    do: "Format berkas harus jpg, png, webp, atau PDF (ekstensi dan tipe harus cocok)."

  defp error_message(:document_content_mismatch),
    do: "Isi berkas tidak cocok dengan formatnya; berkas ditolak."

  defp error_message(:document_too_large), do: "Berkas maks 10 MB."
  defp error_message(:delete_reason_required), do: "Alasan hapus wajib diisi."
  defp error_message(:already_deleted), do: "Dokumen ini sudah dihapus."

  defp error_message({:storage_failed, _reason}),
    do: "Berkas gagal disimpan ke storage, coba lagi."

  defp error_message(%Ecto.Changeset{} = changeset) do
    errors =
      changeset
      |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
        Enum.reduce(opts, message, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)
      end)
      |> Enum.map_join(", ", fn {field, messages} ->
        "#{field} #{Enum.join(messages, ", ")}"
      end)

    "Dokumen ditolak: #{errors}"
  end

  defp error_message(_other), do: "Memproses dokumen gagal, coba lagi."

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      current_path={"/hr/karyawan/#{@employee.id}/dokumen"}
    >
      <.header>
        Dokumen {@employee.name}
        <:subtitle>
          {@employee.employee_code} · {Employee.status_label(@employee.status)}
          <span
            :if={not @employee.active}
            class="badge badge-error h-auto min-h-6 whitespace-nowrap px-2.5 py-1 text-xs font-medium"
          >
            Nonaktif
          </span>
        </:subtitle>
        <:actions>
          <.link navigate={~p"/hr/karyawan/#{@employee.id}"} class="btn btn-ghost min-h-11">
            Detail karyawan
          </.link>
        </:actions>
      </.header>

      <.storage_banner />

      <.completeness_summary completeness={@completeness} />

      <section :if={@can_manage} id="document-upload" class="rounded-box bg-base-200/60 p-4">
        <h2 class="font-semibold">Upload dokumen</h2>
        <p class="mt-1 text-sm text-base-content/70">
          Format jpg/png/webp/PDF, maks 10 MB. Untuk kontrak, samakan tanggal
          kedaluwarsa dengan akhir kontrak karyawan.
        </p>
        <.form
          for={@upload_form}
          id="document-upload-form"
          phx-change="validate_upload"
          phx-submit="upload"
          class="mt-3 space-y-3"
        >
          <.input
            field={@upload_form[:kind]}
            type="select"
            label="Jenis dokumen"
            options={Documents.kind_options()}
          />
          <.input
            field={@upload_form[:title]}
            type="text"
            label="Judul (wajib untuk Lainnya, mis. Sertifikat K3)"
          />
          <.input
            field={@upload_form[:expires_on]}
            type="date"
            label="Tanggal kedaluwarsa (opsional, disarankan kontrak/sertifikat)"
          />
          <.input field={@upload_form[:note]} type="text" label="Catatan (opsional)" />
          <div>
            <label class="label" for={@uploads.document_file.ref}>
              <span class="label-text">Berkas</span>
            </label>
            <.live_file_input upload={@uploads.document_file} class="file-input min-h-11" />
            <p :for={entry <- @uploads.document_file.entries} class="mt-1 text-sm">
              {entry.client_name}
              <span
                :for={err <- upload_errors(@uploads.document_file, entry)}
                class="text-error"
              >
                {upload_error_message(err)}
              </span>
            </p>
            <p :for={err <- upload_errors(@uploads.document_file)} class="text-sm text-error">
              {upload_error_message(err)}
            </p>
          </div>
          <button type="submit" id="document-upload-submit" class="btn btn-primary min-h-11">
            Upload dokumen
          </button>
        </.form>
      </section>

      <section
        :if={@can_manage && @replace_target}
        id="document-replace"
        class="rounded-box bg-base-200/60 p-4 ring-1 ring-primary/40"
      >
        <h2 class="font-semibold">
          Ganti versi: {Documents.document_label(@replace_target)}
        </h2>
        <p class="mt-1 text-sm text-base-content/70">
          Versi baru menjadi yang berlaku; versi lama tetap tersimpan sebagai
          riwayat dan bisa dibuka pihak berhak. Jenis dokumen tidak berubah.
        </p>
        <.form
          for={@replace_form}
          id="document-replace-form"
          phx-change="validate_replace"
          phx-submit="replace"
          class="mt-3 space-y-3"
        >
          <.input field={@replace_form[:title]} type="text" label="Judul" />
          <.input field={@replace_form[:expires_on]} type="date" label="Tanggal kedaluwarsa" />
          <.input field={@replace_form[:note]} type="text" label="Catatan" />
          <div>
            <label class="label" for={@uploads.replace_file.ref}>
              <span class="label-text">Berkas versi baru</span>
            </label>
            <.live_file_input upload={@uploads.replace_file} class="file-input min-h-11" />
            <p :for={entry <- @uploads.replace_file.entries} class="mt-1 text-sm">
              {entry.client_name}
              <span :for={err <- upload_errors(@uploads.replace_file, entry)} class="text-error">
                {upload_error_message(err)}
              </span>
            </p>
            <p :for={err <- upload_errors(@uploads.replace_file)} class="text-sm text-error">
              {upload_error_message(err)}
            </p>
          </div>
          <div class="flex flex-wrap gap-2">
            <button type="submit" id="document-replace-submit" class="btn btn-primary min-h-11">
              Simpan versi baru
            </button>
            <button
              type="button"
              id="document-replace-cancel"
              phx-click="cancel_replace"
              class="btn btn-ghost min-h-11"
            >
              Batal
            </button>
          </div>
        </.form>
      </section>

      <section
        :if={@can_manage && @delete_target}
        id="document-delete"
        class="rounded-box bg-base-200/60 p-4 ring-1 ring-error/40"
      >
        <h2 class="font-semibold">
          Hapus {Documents.document_label(@delete_target)} v{@delete_target.version}?
        </h2>
        <p class="mt-1 text-sm text-base-content/70">
          Berkas dihapus dari storage, metadata + alasan tetap tercatat di audit.
          <span :if={@delete_target.is_current}>
            Ini versi berlaku: seri ini tidak punya versi berlaku lagi sampai
            HR mengupload/ganti versi baru, dan versi lama tidak otomatis
            berlaku kembali.
          </span>
        </p>
        <.form for={%{}} id="document-delete-form" phx-submit="delete" class="mt-3 space-y-3">
          <label class="form-control">
            <span class="label-text">Alasan hapus (wajib)</span>
            <input
              type="text"
              name="reason"
              id="document-delete-reason"
              class="input input-bordered min-h-11"
              placeholder="mis. salah upload, berkas karyawan lain"
            />
          </label>
          <div class="flex flex-wrap gap-2">
            <button type="submit" id="document-delete-submit" class="btn btn-error min-h-11">
              Hapus dokumen
            </button>
            <button
              type="button"
              id="document-delete-cancel"
              phx-click="cancel_delete"
              class="btn btn-ghost min-h-11"
            >
              Batal
            </button>
          </div>
        </.form>
      </section>

      <section id="document-list" class="space-y-3">
        <h2 class="text-lg font-semibold">Arsip dokumen</h2>
        <p :if={@groups == []} id="document-list-empty" class="text-sm">
          Belum ada dokumen terarsip untuk karyawan ini.
        </p>
        <.document_groups_by_kind groups={@groups} today={@today} manage={@can_manage} />
      </section>
    </Layouts.app>
    """
  end

  defp upload_error_message(:too_large), do: "Berkas maks 10 MB."
  defp upload_error_message(:not_accepted), do: "Format harus jpg, png, webp, atau PDF."
  defp upload_error_message(:too_many_files), do: "Satu berkas saja."
  defp upload_error_message(_other), do: "Berkas tidak valid."
end
