defmodule HrisWeb.LaporK3Live do
  @moduledoc """
  Lapor K3 karyawan (FR-19 Sprint 21): `/lapor-k3`, login wajib +
  permission `k3.report` diperiksa konteks. Formulir pendek mobile
  (target <1 menit) + foto maks 5, peringatan anti duplikat lunak,
  Laporan Saya ringkas, CAPA tugas saya (selesai + bukti).
  Pelapor anonim terhadap atasan, tercatat sistem (OI-59).
  Navigasi bawah HP tetap 6 menu.
  """
  use HrisWeb, :live_view

  import HrisWeb.K3Components

  alias Hris.{Attendance, Documents, Employees, Safety}
  alias Hris.Safety.Report

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Safety.employee_for_user(user)
    now_jakarta = Attendance.utc_now() |> Attendance.to_jakarta()

    {:ok,
     socket
     |> assign(:page_title, "Lapor K3")
     |> assign(:employee, employee)
     |> assign(:can_report, Safety.can_report?(user))
     |> assign(:can_manage, Safety.can_manage?(user))
     |> assign(:storage_blocked, Documents.storage_blocked?())
     |> assign(:departments, Employees.list_departments())
     |> assign(:duplicate_warning, [])
     |> assign(:pending_params, nil)
     |> assign(:capa_target, nil)
     |> assign_form(%{
       "kind" => "near_miss",
       "occurred_at" => Calendar.strftime(now_jakarta, "%Y-%m-%dT%H:%M"),
       "area" => "",
       "department_id" => employee && employee.department_id,
       "description" => "",
       "has_victim" => false,
       "field_reporter_name" => ""
     })
     |> allow_upload(:photos,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: Safety.max_photos(),
       max_file_size: Documents.max_bytes()
     )
     |> allow_upload(:capa_photos,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: Safety.max_photos(),
       max_file_size: Documents.max_bytes()
     )
     |> load_data()}
  end

  defp assign_form(socket, params) do
    assign(socket, :form, to_form(params, as: :report))
  end

  defp load_data(socket) do
    user = socket.assigns.current_scope.user

    socket
    |> assign(:my_reports, Safety.list_my_reports(user))
    |> assign(:my_capas, Safety.list_my_capas(user))
    |> assign(:today, Attendance.jakarta_today())
  end

  @impl true
  def handle_event("validate", %{"report" => params}, socket) do
    {:noreply, assign_form(socket, params)}
  end

  def handle_event("submit", %{"report" => params}, socket) do
    duplicates = Safety.possible_duplicates(params)

    if duplicates != [] and socket.assigns.pending_params != params do
      {:noreply,
       socket
       |> assign(:duplicate_warning, duplicates)
       |> assign(:pending_params, params)
       |> assign_form(params)
       |> put_flash(
         :error,
         "Mungkin sudah dilaporkan: ada laporan area + jenis sama dalam 2 jam terakhir. " <>
           "Periksa peringatan di bawah, lalu tekan \"Tetap Simpan\" bila ini kejadian berbeda."
       )}
    else
      do_submit(socket, params)
    end
  end

  def handle_event("submit_confirmed", _params, socket) do
    case socket.assigns.pending_params do
      nil -> {:noreply, socket}
      params -> do_submit(socket, params)
    end
  end

  def handle_event("cancel_upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :photos, ref)}
  end

  def handle_event("select_capa", %{"id" => id}, socket) do
    capa = Enum.find(socket.assigns.my_capas, &(to_string(&1.id) == id))
    {:noreply, assign(socket, :capa_target, capa)}
  end

  def handle_event("complete_capa", %{"capa" => params}, socket) do
    user = socket.assigns.current_scope.user

    case socket.assigns.capa_target do
      nil ->
        {:noreply, put_flash(socket, :error, "Pilih CAPA terlebih dahulu.")}

      capa ->
        case consume_files(socket, :capa_photos) do
          {:ok, files, socket} ->
            case Safety.complete_capa(user, capa, params["evidence_note"], files) do
              {:ok, _report} ->
                {:noreply,
                 socket
                 |> assign(:capa_target, nil)
                 |> put_flash(:info, "CAPA ditandai selesai, menunggu verifikasi pihak lain.")
                 |> load_data()}

              {:error, reason} ->
                {:noreply, put_flash(socket, :error, error_message(reason))}
            end

          {:error, message, socket} ->
            {:noreply, put_flash(socket, :error, message)}
        end
    end
  end

  defp do_submit(socket, params) do
    user = socket.assigns.current_scope.user

    case consume_files(socket, :photos) do
      {:ok, files, socket} ->
        case Safety.create_report(user, params, files) do
          {:ok, report} ->
            {:noreply,
             socket
             |> assign(:duplicate_warning, [])
             |> assign(:pending_params, nil)
             |> put_flash(
               :info,
               "Laporan K3 ##{report.id} terkirim dan belum ditriase. " <>
                 "Nama Anda sebagai pelapor hanya terlihat tim K3/HR, bukan atasan."
             )
             |> load_data()}

          {:error, reason} ->
            {:noreply,
             socket
             |> assign(:pending_params, nil)
             |> put_flash(:error, error_message(reason))}
        end

      {:error, message, socket} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp consume_files(socket, upload_name) do
    upload = Map.fetch!(socket.assigns.uploads, upload_name)

    if Enum.any?(upload.entries, &(upload_errors(upload, &1) != [])) do
      {:error, "Berkas tidak valid: jpg/png/webp atau PDF, maks 10 MB, maks 5 berkas.", socket}
    else
      files =
        consume_uploaded_entries(socket, upload_name, fn %{path: path}, entry ->
          {:ok,
           %{
             binary: File.read!(path),
             content_type: entry.client_type,
             filename: entry.client_name
           }}
        end)

      {:ok, files, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/lapor-k3">
      <.header>
        Lapor K3
        <:subtitle>
          Laporkan insiden, nyaris celaka, kondisi atau tindakan tidak aman.
          Nama pelapor hanya terlihat tim K3/HR — atasan dan rekan tidak melihatnya.
          Laporan dipakai memperbaiki sistem, bukan menghukum pelapor.
        </:subtitle>
      </.header>

      <div :if={not @can_report} id="k3-no-permission" class="alert alert-warning">
        Akun Anda tidak memiliki izin melapor K3 (k3.report). Sampaikan kejadian
        langsung ke atasan/HR agar dicatat atas nama kejadian.
      </div>

      <section
        :if={@can_report}
        id="k3-report-form-section"
        class="rounded-box bg-base-200/60 p-4 sm:p-5"
      >
        <h2 class="pb-1 text-lg font-semibold tracking-tight">Laporan Baru</h2>
        <p class="pb-3 text-sm leading-relaxed text-base-content/70">
          Isi seperlunya, target di bawah satu menit. Foto membantu tim K3
          memahami lokasi/keadaan.
        </p>
        <p :if={@storage_blocked} class="alert alert-warning mb-3 text-sm">
          Penyimpanan foto belum terkonfigurasi di produksi: laporan tanpa foto
          tetap bisa dikirim, upload foto diblokir sampai admin memasang secret R2_*.
        </p>

        <.form
          for={@form}
          id="k3-report-form"
          phx-change="validate"
          phx-submit="submit"
          class="grid gap-3 sm:grid-cols-2"
        >
          <.input
            field={@form[:kind]}
            type="select"
            label="Jenis laporan"
            options={for kind <- Report.kinds(), do: {Report.kind_label(kind), kind}}
            required
          />
          <.input
            field={@form[:occurred_at]}
            type="datetime-local"
            label="Waktu kejadian (WIB)"
            required
          />
          <.input
            field={@form[:area]}
            label="Area / lokasi"
            placeholder="mis. Line produksi 2, dekat mesin press"
            required
          />
          <.input
            field={@form[:department_id]}
            type="select"
            label="Departemen"
            prompt="— tanpa departemen —"
            options={for department <- @departments, do: {department.name, department.id}}
          />
          <div class="sm:col-span-2">
            <.input
              field={@form[:description]}
              type="textarea"
              label="Uraian kejadian"
              placeholder="Apa yang terjadi / ditemukan? Sebutkan keadaan dan bahayanya."
              required
            />
          </div>
          <.input
            field={@form[:has_victim]}
            type="checkbox"
            label="Ada korban cedera"
          />
          <.input
            :if={@can_manage}
            field={@form[:field_reporter_name]}
            label="Nama pelapor lapangan (bila melaporkan atas nama kejadian)"
            placeholder="Kosongkan bila laporan Anda sendiri"
          />
          <div class="sm:col-span-2">
            <label class="label" for={@uploads.photos.ref}>
              <span class="label-text font-medium">Foto (maks 5, jpg/png/webp/PDF, maks 10 MB)</span>
            </label>
            <.live_file_input
              upload={@uploads.photos}
              capture="environment"
              class="file-input min-h-11 w-full"
            />
            <ul class="space-y-1 pt-2 text-sm">
              <li :for={entry <- @uploads.photos.entries} class="flex items-center gap-2">
                <span class="min-w-0 truncate">{entry.client_name}</span>
                <button
                  type="button"
                  phx-click="cancel_upload"
                  phx-value-ref={entry.ref}
                  class="btn btn-ghost btn-xs min-h-11"
                  aria-label="Batalkan berkas"
                >
                  Batal
                </button>
                <span :for={err <- upload_errors(@uploads.photos, entry)} class="text-error">
                  {upload_error_text(err)}
                </span>
              </li>
            </ul>
            <p class="pt-1 text-xs leading-relaxed text-base-content/60">
              Foto hanya terlihat tim K3/HR dan investigator, tidak tampil di daftar/panel.
            </p>
          </div>

          <div
            :if={@duplicate_warning != []}
            id="k3-duplicate-warning"
            class="alert alert-warning sm:col-span-2"
          >
            <div>
              <p class="font-semibold">Mungkin sudah dilaporkan</p>
              <ul class="list-disc ps-5 text-sm">
                <li :for={dup <- @duplicate_warning}>
                  Laporan #{dup.id} — {Report.kind_label(dup.kind)} di {dup.area},
                  masuk {Safety.format_datetime(dup.inserted_at)}
                </li>
              </ul>
              <p class="pt-1 text-sm">
                Bila ini kejadian yang sama, tidak perlu lapor lagi. Bila berbeda,
                tekan Tetap Simpan.
              </p>
            </div>
          </div>

          <div class="flex flex-wrap gap-2 sm:col-span-2">
            <button type="submit" id="k3-report-submit" class="btn btn-primary min-h-11">
              <.icon name="hero-shield-check" class="size-5" /> Kirim Laporan
            </button>
            <button
              :if={@duplicate_warning != []}
              type="button"
              id="k3-report-submit-confirmed"
              phx-click="submit_confirmed"
              class="btn btn-warning min-h-11"
            >
              Tetap Simpan
            </button>
          </div>
        </.form>
      </section>

      <section id="k3-my-capa" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <div class="flex flex-wrap items-center justify-between gap-2 pb-3">
          <h2 class="text-lg font-semibold tracking-tight">Tindakan Korektif Tugas Saya</h2>
          <span class="badge badge-ghost whitespace-nowrap tabular-nums">
            {length(@my_capas)} tampil
          </span>
        </div>
        <div
          :if={@my_capas == []}
          id="k3-my-capa-empty"
          class="rounded-box bg-base-100 px-4 py-6 text-center ring-1 ring-dashed ring-base-300"
        >
          <p class="text-sm text-base-content/70">
            Belum ada tindakan korektif yang ditugaskan ke Anda.
          </p>
        </div>
        <ul class="space-y-3">
          <li
            :for={capa <- @my_capas}
            id={"k3-my-capa-#{capa.id}"}
            class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60"
          >
            <div class="flex flex-wrap items-center justify-between gap-x-3 gap-y-2">
              <span class="min-w-0 font-semibold break-words">{capa.description}</span>
              <.capa_status_badge status={capa.status} />
            </div>
            <p class="pt-1 text-sm leading-relaxed text-base-content/70 break-words">
              Laporan K3 #{capa.report_id} · tenggat {Safety.format_date(capa.due_on)}
              <span
                :if={Hris.Safety.CorrectiveAction.overdue?(capa, @today)}
                class="font-semibold text-error"
              >
                · lewat tenggat
              </span>
            </p>
            <p
              :if={capa.verification_rejection_reason}
              class="pt-1 text-sm text-error break-words"
            >
              Verifikasi ditolak: {capa.verification_rejection_reason}
            </p>
            <button
              :if={capa.status == "terbuka"}
              type="button"
              phx-click="select_capa"
              phx-value-id={capa.id}
              id={"k3-complete-capa-#{capa.id}"}
              class="btn btn-outline btn-sm mt-2 min-h-11"
            >
              Tandai Selesai + Bukti
            </button>
          </li>
        </ul>

        <.form
          :if={@capa_target}
          for={to_form(%{"evidence_note" => ""}, as: :capa)}
          id="k3-capa-complete-form"
          phx-submit="complete_capa"
          class="mt-4 grid gap-3 rounded-box bg-base-100 p-4 ring-1 ring-base-300/60"
        >
          <h3 class="font-semibold break-words">Selesaikan: {@capa_target.description}</h3>
          <.input
            name="capa[evidence_note]"
            value=""
            type="textarea"
            label="Catatan bukti selesai"
            placeholder="Apa yang sudah dilakukan?"
          />
          <div>
            <label class="label" for={@uploads.capa_photos.ref}>
              <span class="label-text font-medium">Foto bukti (maks 5)</span>
            </label>
            <.live_file_input upload={@uploads.capa_photos} class="file-input min-h-11 w-full" />
          </div>
          <div>
            <button type="submit" id="k3-capa-complete-submit" class="btn btn-primary min-h-11">
              Kirim Bukti — Menunggu Verifikasi
            </button>
          </div>
        </.form>
      </section>

      <section id="k3-my-reports" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <div class="flex flex-wrap items-center justify-between gap-2 pb-3">
          <h2 class="text-lg font-semibold tracking-tight">Laporan Saya</h2>
          <span class="badge badge-ghost whitespace-nowrap tabular-nums">
            {length(@my_reports)} tampil
          </span>
        </div>
        <div
          :if={@my_reports == []}
          id="k3-my-reports-empty"
          class="rounded-box bg-base-100 px-4 py-8 text-center ring-1 ring-dashed ring-base-300"
        >
          <.icon name="hero-shield-check" class="mx-auto size-10 text-base-content/40" />
          <p class="mx-auto max-w-md pt-2 text-sm leading-relaxed text-base-content/70">
            Belum ada laporan dari Anda. Melapor near-miss dan kondisi tidak aman
            membantu mencegah kecelakaan berikutnya.
          </p>
        </div>
        <ul class="space-y-3">
          <li
            :for={report <- @my_reports}
            id={"k3-my-report-#{report.id}"}
            class="rounded-box bg-base-100 p-4 ring-1 ring-base-300/60"
          >
            <div class="flex flex-wrap items-center justify-between gap-x-3 gap-y-2">
              <span class="min-w-0 font-semibold break-words">
                #{report.id} · {Report.kind_label(report.kind)} · {report.area}
              </span>
              <.k3_status_badge status={report.status} />
            </div>
            <p class="pt-1 text-sm leading-relaxed text-base-content/70 break-words">
              Kejadian {Safety.format_datetime(report.occurred_at)} ·
              dilaporkan {Safety.format_datetime(report.inserted_at)}
              <span :if={Safety.late_hours(report) >= 24}>
                · terlambat {Safety.late_hours(report)} jam (tetap diterima)
              </span>
            </p>
            <p class="pt-1 text-sm leading-relaxed break-words">{report.description}</p>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  defp upload_error_text(:too_large), do: "Berkas maks 10 MB."
  defp upload_error_text(:not_accepted), do: "Format harus jpg/png/webp/PDF."
  defp upload_error_text(:too_many_files), do: "Maks 5 berkas."
  defp upload_error_text(_error), do: "Berkas tidak valid."
end
