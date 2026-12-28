defmodule HrisWeb.Hr.BpjsRecapLive.Index do
  @moduledoc """
  Rekap BPJS untuk pembayaran (FR-23 Sprint 23 §5.1/§5.3/§9):
  Penggajian → Rekap BPJS, izin `payroll.view`/`payroll.manage`.

  Pilih periode run: ringkasan per lembaga (Kesehatan vs
  Ketenagakerjaan: peserta, porsi karyawan/perusahaan, total
  setor), total beban perusahaan, rincian per karyawan per
  program (kartu di mobile, tabel di desktop), peringatan merah
  selisih rincian vs total slip/snapshot persetujuan, unduh
  laporan `bpjs` (`reports.export_payroll`), tandai terbayar per
  lembaga + tanggal/catatan/bukti privat dan batal beralasan
  (`payroll.manage`). Run belum terbit hanya pratinjau berlabel
  dan tidak bisa ditandai terbayar. Angka dibaca dari rincian
  slip, tidak dihitung ulang; nomor kepesertaan tidak disimpan.
  """
  use HrisWeb, :live_view

  import HrisWeb.ReportExportComponents

  alias Hris.Attendance
  alias Hris.Bpjs
  alias Hris.Documents
  alias Hris.Employees.Employee
  alias Hris.Payroll
  alias Hris.Payroll.Run

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_scope.user
    runs = Payroll.list_runs()

    {:ok,
     socket
     |> assign(:page_title, "Rekap BPJS")
     |> assign(:runs, runs)
     |> assign(:can_manage, Bpjs.can_manage?(user))
     |> assign(
       :can_export,
       Hris.Authorization.can?(user, "reports.export_payroll")
     )
     |> assign(:today, Attendance.jakarta_today())
     |> allow_upload(:proof_kesehatan,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: 1,
       max_file_size: Documents.max_bytes()
     )
     |> allow_upload(:proof_ketenagakerjaan,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: 1,
       max_file_size: Documents.max_bytes()
     )
     |> load(params["run_id"])}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, load(socket, params["run_id"])}
  end

  defp load(socket, run_id) do
    runs = socket.assigns.runs

    run =
      Enum.find(runs, &(to_string(&1.id) == to_string(run_id))) ||
        Enum.find(runs, &(&1.status == "published")) ||
        List.first(runs)

    recap = run && Bpjs.recap(run)

    socket
    |> assign(:run, run)
    |> assign(:recap, recap)
    |> assign(:history, if(run, do: Bpjs.list_run_history(run), else: []))
  end

  defp reload(socket), do: load(socket, socket.assigns.run && socket.assigns.run.id)

  @impl true
  def handle_event("select_run", %{"run_id" => run_id}, socket) do
    {:noreply, push_patch(socket, to: ~p"/hr/penggajian/rekap-bpjs?run_id=#{run_id}")}
  end

  def handle_event("validate_upload", _params, socket), do: {:noreply, socket}

  def handle_event("mark_paid", %{"institution" => institution} = params, socket) do
    user = socket.assigns.current_scope.user
    run = socket.assigns.run

    with {:ok, file, socket} <- consume_proof(socket, institution) do
      attrs = %{
        "paid_on" => params["paid_on"],
        "note" => params["note"],
        "recorded_late" => params["recorded_late"]
      }

      case Bpjs.mark_paid(run, institution, attrs, user, file) do
        {:ok, recap} ->
          {:noreply,
           socket
           |> put_flash(
             :info,
             "#{Bpjs.institution_label(institution)} ditandai terbayar " <>
               "(#{fmt_date(recap.paid_on)}#{if recap.recorded_late, do: ", dicatat susulan", else: ""})."
           )
           |> reload()}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, error_message(reason))}
      end
    else
      {:error, message, socket} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("cancel_paid", %{"institution" => institution, "reason" => reason}, socket) do
    user = socket.assigns.current_scope.user
    stored = socket.assigns.recap && socket.assigns.recap.recaps[institution]

    cond do
      is_nil(stored) ->
        {:noreply, put_flash(socket, :error, "Rekap lembaga itu belum ditandai terbayar.")}

      true ->
        case Bpjs.cancel_paid(stored, reason, user) do
          {:ok, _recap} ->
            {:noreply,
             socket
             |> put_flash(
               :info,
               "Tanda terbayar #{Bpjs.institution_label(institution)} dibatalkan beralasan."
             )
             |> reload()}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, error_message(reason))}
        end
    end
  end

  def handle_event("attach_proof", %{"institution" => institution}, socket) do
    user = socket.assigns.current_scope.user
    stored = socket.assigns.recap && socket.assigns.recap.recaps[institution]

    cond do
      is_nil(stored) ->
        {:noreply, put_flash(socket, :error, "Tandai terbayar dulu sebelum mengunggah bukti.")}

      true ->
        with {:ok, file, socket} <- consume_proof(socket, institution) do
          case Bpjs.attach_proof(stored, user, file) do
            {:ok, _recap} ->
              {:noreply,
               socket
               |> put_flash(
                 :info,
                 "Bukti bayar #{Bpjs.institution_label(institution)} tersimpan."
               )
               |> reload()}

            {:error, reason} ->
              {:noreply, put_flash(socket, :error, error_message(reason))}
          end
        else
          {:error, message, socket} -> {:noreply, put_flash(socket, :error, message)}
        end
    end
  end

  defp consume_proof(socket, institution) do
    upload_name =
      case institution do
        "kesehatan" -> :proof_kesehatan
        "ketenagakerjaan" -> :proof_ketenagakerjaan
        _other -> nil
      end

    if is_nil(upload_name) do
      {:error, "Lembaga tidak dikenal.", socket}
    else
      upload = Map.fetch!(socket.assigns.uploads, upload_name)

      cond do
        upload.entries == [] ->
          {:ok, nil, socket}

        Enum.any?(upload.entries, &(upload_errors(upload, &1) != [])) ->
          {:error, "Berkas bukti tidak valid: jpg/png/webp atau PDF, maks 10 MB.", socket}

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
  end

  defp error_message(:unauthorized),
    do: "Anda tidak memiliki izin menandai terbayar (payroll.manage)."

  defp error_message(:not_published),
    do: "Run belum terbit — pratinjau rekap tidak bisa ditandai terbayar."

  defp error_message(:discrepancy),
    do:
      "Ada selisih rincian BPJS vs total slip/snapshot persetujuan. " <>
        "Bereskan dulu sebelum ditandai terbayar."

  defp error_message(:already_paid), do: "Lembaga ini sudah ditandai terbayar."
  defp error_message(:not_paid), do: "Lembaga ini belum ditandai terbayar."
  defp error_message(:paid_on_required), do: "Tanggal bayar wajib diisi dengan tanggal valid."
  defp error_message(:paid_on_in_future), do: "Tanggal bayar tidak boleh di masa depan."
  defp error_message(:reason_required), do: "Alasan pembatalan wajib diisi."
  defp error_message(:invalid_institution), do: "Lembaga tidak dikenal."

  defp error_message(:storage_not_configured),
    do:
      "Penyimpanan bukti belum terkonfigurasi di produksi, unggah bukti diblokir. " <>
        "Hubungi admin untuk memasang secret R2_*."

  defp error_message(:document_file_required), do: "Pilih berkas bukti terlebih dahulu."

  defp error_message(:document_invalid_type),
    do: "Format bukti harus jpg, png, webp, atau PDF (ekstensi dan tipe harus cocok)."

  defp error_message(:document_content_mismatch),
    do: "Isi berkas bukti tidak cocok dengan formatnya; berkas ditolak."

  defp error_message(:document_too_large), do: "Berkas bukti maks 10 MB."

  defp error_message({:storage_failed, _reason}),
    do: "Bukti gagal disimpan ke storage, coba lagi."

  defp error_message(%Ecto.Changeset{} = changeset) do
    errors =
      changeset
      |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
        Enum.reduce(opts, message, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)
      end)
      |> Enum.map_join(", ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)

    "Rekap BPJS ditolak: #{errors}"
  end

  defp error_message(_other), do: "Memproses rekap BPJS gagal, coba lagi."

  defp rp(amount), do: Payroll.format_rupiah(amount)
  defp fmt_date(nil), do: "-"
  defp fmt_date(date), do: Calendar.strftime(date, "%d/%m/%Y")

  defp upload_name("kesehatan"), do: :proof_kesehatan
  defp upload_name("ketenagakerjaan"), do: :proof_ketenagakerjaan

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/penggajian">
      <.header>
        Rekap BPJS
        <:subtitle>
          Iuran per periode dari rincian slip payroll (tidak dihitung ulang):
          total per lembaga siap setor, status terbayar manual teraudit.
          Nomor kepesertaan tidak disimpan sistem.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/hr/penggajian"} class="btn btn-ghost min-h-11">Penggajian</.link>
          <.report_export_button
            :if={@can_export && @run}
            id="unduh-laporan-bpjs"
            report="bpjs"
            params={%{"run_id" => @run.id}}
            datasets={[{"ringkasan", "Ringkasan Lembaga"}, {"karyawan", "Per Karyawan"}]}
            pdf_note="PDF ringkasan per lembaga saja; rincian per karyawan hanya CSV/XLSX. Tanpa nomor kepesertaan."
          />
        </:actions>
      </.header>

      <p :if={@runs == []} id="bpjs-recap-empty" class="mt-3 text-sm">
        Belum ada periode payroll. Buat dan terbitkan run payroll dulu di halaman Penggajian.
      </p>

      <div :if={@run} id="bpjs-recap-page" class="space-y-4">
        <.form
          for={%{}}
          id="bpjs-run-selector"
          phx-change="select_run"
          class="flex flex-wrap items-end gap-3"
        >
          <label class="form-control">
            <span class="label-text">Periode run payroll</span>
            <select name="run_id" id="bpjs-run-id" class="select select-bordered min-h-11">
              <option
                :for={run <- @runs}
                value={run.id}
                selected={run.id == @run.id}
              >
                Gajian {fmt_date(run.payday_date)} · cut-off {fmt_date(run.period_start)}–{fmt_date(
                  run.period_end
                )} · {Run.status_label(run.status)}
              </option>
            </select>
          </label>
          <.link
            navigate={~p"/hr/penggajian/#{@run.id}"}
            id="bpjs-open-run"
            class="btn btn-outline min-h-11"
          >
            Buka Run
          </.link>
        </.form>

        <div
          :if={@recap.preview?}
          id="bpjs-preview-label"
          class="alert alert-warning"
          role="alert"
        >
          <p>
            <strong>Pratinjau — belum terbit.</strong>
            Run ini berstatus {Run.status_label(@run.status)}; angka bisa berubah
            dan rekap <strong>tidak bisa ditandai terbayar</strong> sebelum run diterbitkan.
          </p>
        </div>

        <div
          :if={@recap.has_discrepancy?}
          id="bpjs-discrepancy-alert"
          class="alert alert-error"
          role="alert"
        >
          <div>
            <p class="font-semibold">
              Selisih rincian BPJS — harus dibereskan sebelum ditandai terbayar.
            </p>
            <p class="text-sm">
              Rekap memakai rincian per program; total slip/snapshot persetujuan
              berbeda (mis. koreksi total BPJS manual yang tidak mengubah rincian).
            </p>
            <ul class="list-disc ps-5 text-sm">
              <li :for={row <- @recap.discrepancies} id={"bpjs-discrepancy-#{row.employee.id}"}>
                {row.employee.name}: selisih karyawan {rp(row.diff_employee)},
                selisih perusahaan {rp(row.diff_employer)} (rincian {rp(row.employee_total)}/{rp(
                  row.employer_total
                )} vs slip {rp(row.slip_employee_total)}/{rp(row.slip_employer_total)}).
              </li>
              <li :if={@recap.approval && @recap.approval.discrepancy?} id="bpjs-approval-discrepancy">
                Snapshot persetujuan run: karyawan {rp(@recap.approval.bpjs_employee)},
                perusahaan {rp(@recap.approval.bpjs_employer)} — selisih vs rincian
                karyawan {rp(@recap.approval.diff_employee)},
                perusahaan {rp(@recap.approval.diff_employer)}.
              </li>
            </ul>
          </div>
        </div>

        <section
          id="bpjs-summary"
          aria-label="Ringkasan rekap BPJS per lembaga"
          class="grid grid-cols-2 gap-3 lg:grid-cols-4"
        >
          <div
            :for={institution <- Bpjs.institutions()}
            id={"bpjs-summary-#{institution}"}
            class="rounded-box bg-base-200/60 p-4"
          >
            <p class="text-sm text-base-content/70">{Bpjs.institution_label(institution)}</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {rp(@recap.summary[institution].total)}
            </p>
            <p class="text-xs text-base-content/70">
              {@recap.summary[institution].participants} peserta · karyawan {rp(
                @recap.summary[institution].employee_total
              )} · perusahaan {rp(@recap.summary[institution].employer_total)}
            </p>
            <span
              :if={@recap.recaps[institution] && @recap.recaps[institution].status == "terbayar"}
              class="badge badge-success mt-1 whitespace-nowrap"
            >
              Terbayar {fmt_date(@recap.recaps[institution].paid_on)}
            </span>
            <span
              :if={
                is_nil(@recap.recaps[institution]) || @recap.recaps[institution].status != "terbayar"
              }
              class="badge badge-warning mt-1 whitespace-nowrap"
            >
              Belum dibayar
            </span>
          </div>
          <div id="bpjs-summary-employer-burden" class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Total beban perusahaan</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {rp(@recap.totals.employer_total)}
            </p>
            <p class="text-xs text-base-content/70">Di luar gaji, semua lembaga.</p>
          </div>
          <div id="bpjs-summary-total" class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Total setor semua lembaga</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{rp(@recap.totals.total)}</p>
            <p class="text-xs text-base-content/70">
              Porsi karyawan {rp(@recap.totals.employee_total)} · {@recap.totals.payslip_count} slip
            </p>
          </div>
        </section>

        <p :if={is_nil(@recap.approval)} id="bpjs-no-approval-snapshot" class="text-sm opacity-70">
          Run ini tidak punya snapshot total persetujuan (run lama sebelum maker-checker);
          pemeriksaan selisih memakai total slip saja.
        </p>

        <section class="grid gap-4 lg:grid-cols-2">
          <article
            :for={institution <- Bpjs.institutions()}
            id={"bpjs-institution-#{institution}"}
            class="rounded-box bg-base-200/60 p-4 sm:p-5"
          >
            <h2 class="flex flex-wrap items-center gap-2 text-lg font-semibold tracking-tight">
              {Bpjs.institution_label(institution)}
              <span
                :if={@recap.recaps[institution] && @recap.recaps[institution].status == "terbayar"}
                class="badge badge-success whitespace-nowrap"
              >
                Terbayar
              </span>
              <span
                :if={
                  is_nil(@recap.recaps[institution]) ||
                    @recap.recaps[institution].status != "terbayar"
                }
                class="badge badge-warning whitespace-nowrap"
              >
                Belum dibayar
              </span>
              <span
                :if={@recap.recaps[institution] && @recap.recaps[institution].recorded_late}
                class="badge badge-outline whitespace-nowrap"
              >
                Dicatat susulan
              </span>
            </h2>
            <dl class="mt-2 grid grid-cols-2 gap-2 text-sm">
              <div>
                <dt class="text-base-content/70">Peserta</dt>
                <dd class="font-medium tabular-nums">{@recap.summary[institution].participants}</dd>
              </div>
              <div>
                <dt class="text-base-content/70">Total disetor</dt>
                <dd class="font-medium tabular-nums">{rp(@recap.summary[institution].total)}</dd>
              </div>
              <div>
                <dt class="text-base-content/70">Porsi karyawan</dt>
                <dd class="tabular-nums">{rp(@recap.summary[institution].employee_total)}</dd>
              </div>
              <div>
                <dt class="text-base-content/70">Porsi perusahaan</dt>
                <dd class="tabular-nums">{rp(@recap.summary[institution].employer_total)}</dd>
              </div>
            </dl>

            <div
              :if={@recap.recaps[institution] && @recap.recaps[institution].status == "terbayar"}
              id={"bpjs-paid-detail-#{institution}"}
              class="mt-3 space-y-1 text-sm"
            >
              <p>
                Dibayar {fmt_date(@recap.recaps[institution].paid_on)}
                <span :if={@recap.recaps[institution].paid_by}>
                  oleh {@recap.recaps[institution].paid_by.email}
                </span>
                <span :if={@recap.recaps[institution].recorded_late}>(dicatat susulan)</span>
              </p>
              <p :if={@recap.recaps[institution].note}>
                Catatan: {@recap.recaps[institution].note}
              </p>
              <p :if={@recap.recaps[institution].proof_storage_key}>
                Bukti:
                <a
                  id={"bpjs-proof-view-#{institution}"}
                  href={~p"/hr/penggajian/rekap-bpjs/bukti/#{@recap.recaps[institution].id}"}
                  class="link"
                  target="_blank"
                  rel="noopener"
                >
                  Lihat {@recap.recaps[institution].proof_filename}
                </a>
                ·
                <a
                  id={"bpjs-proof-download-#{institution}"}
                  href={~p"/hr/penggajian/rekap-bpjs/bukti/#{@recap.recaps[institution].id}?unduh=1"}
                  class="link"
                  download
                >
                  Unduh
                </a>
              </p>

              <.form
                :if={@can_manage}
                for={%{}}
                id={"bpjs-attach-proof-#{institution}"}
                phx-change="validate_upload"
                phx-submit="attach_proof"
                class="mt-2 flex flex-wrap items-end gap-2"
              >
                <input type="hidden" name="institution" value={institution} />
                <label class="form-control">
                  <span class="label-text">Unggah/ganti bukti bayar (opsional)</span>
                  <.live_file_input
                    upload={Map.fetch!(@uploads, upload_name(institution))}
                    class="file-input min-h-11"
                  />
                </label>
                <.button id={"bpjs-attach-proof-submit-#{institution}"}>Simpan Bukti</.button>
              </.form>

              <.form
                :if={@can_manage}
                for={%{}}
                id={"bpjs-cancel-paid-#{institution}"}
                phx-submit="cancel_paid"
                class="mt-2 flex flex-wrap items-end gap-2"
              >
                <input type="hidden" name="institution" value={institution} />
                <label class="form-control">
                  <span class="label-text">Alasan pembatalan (wajib)</span>
                  <input type="text" name="reason" class="input input-bordered min-h-11" />
                </label>
                <.button id={"bpjs-cancel-paid-submit-#{institution}"}>
                  Batalkan Tanda Terbayar
                </.button>
              </.form>
            </div>

            <.form
              :if={
                @can_manage &&
                  (is_nil(@recap.recaps[institution]) ||
                     @recap.recaps[institution].status != "terbayar")
              }
              for={%{}}
              id={"bpjs-mark-paid-#{institution}"}
              phx-change="validate_upload"
              phx-submit="mark_paid"
              class="mt-3 grid items-end gap-2 sm:grid-cols-2"
            >
              <input type="hidden" name="institution" value={institution} />
              <label class="form-control">
                <span class="label-text">Tanggal bayar</span>
                <input
                  type="date"
                  name="paid_on"
                  value={Date.to_iso8601(@today)}
                  max={Date.to_iso8601(@today)}
                  class="input input-bordered min-h-11"
                  required
                />
              </label>
              <label class="form-control">
                <span class="label-text">Catatan (nomor billing/VA, opsional)</span>
                <input type="text" name="note" class="input input-bordered min-h-11" />
              </label>
              <label class="form-control sm:col-span-2">
                <span class="label-text">Bukti bayar (opsional, jpg/png/webp/PDF maks 10 MB)</span>
                <.live_file_input
                  upload={Map.fetch!(@uploads, upload_name(institution))}
                  class="file-input min-h-11"
                />
              </label>
              <label class="label cursor-pointer justify-start gap-2 sm:col-span-2">
                <input type="checkbox" name="recorded_late" value="true" class="checkbox" />
                <span class="label-text">
                  Dicatat susulan (pembayaran sudah terjadi sebelumnya, mis. periode lama)
                </span>
              </label>
              <div class="sm:col-span-2">
                <.button
                  id={"bpjs-mark-paid-submit-#{institution}"}
                  disabled={not @recap.can_mark_paid?}
                >
                  Tandai {Bpjs.institution_label(institution)} Terbayar
                </.button>
                <p :if={@recap.preview?} class="mt-1 text-xs text-warning">
                  Belum bisa ditandai: run belum terbit (pratinjau).
                </p>
                <p :if={@recap.has_discrepancy?} class="mt-1 text-xs text-error">
                  Belum bisa ditandai: selisih rincian harus dibereskan dulu.
                </p>
              </div>
            </.form>
            <p
              :if={
                not @can_manage &&
                  (is_nil(@recap.recaps[institution]) ||
                     @recap.recaps[institution].status != "terbayar")
              }
              class="mt-3 text-sm opacity-70"
            >
              Menandai terbayar butuh izin payroll.manage.
            </p>
          </article>
        </section>

        <section id="bpjs-employees" class="rounded-box bg-base-200/60 p-4 sm:p-5">
          <div class="flex flex-wrap items-center justify-between gap-2 pb-3">
            <h2 class="text-lg font-semibold tracking-tight">Per Karyawan per Program</h2>
            <span class="badge badge-ghost whitespace-nowrap tabular-nums">
              {length(@recap.rows)} karyawan
            </span>
          </div>
          <p :if={@recap.rows == []} id="bpjs-employees-empty" class="text-sm">
            Belum ada slip pada run ini.
          </p>

          <div class="space-y-3 md:hidden">
            <article
              :for={row <- @recap.rows}
              id={"bpjs-card-#{row.employee.id}"}
              class={[
                "rounded-box bg-base-100 p-4 ring-1",
                if(row.discrepancy?, do: "ring-error", else: "ring-base-300/60")
              ]}
            >
              <div class="flex flex-wrap items-center gap-2">
                <span class="font-medium break-words">{row.employee.name}</span>
                <span class="badge badge-ghost whitespace-nowrap">
                  {Employee.status_label(row.employee_status)}
                </span>
                <span :if={row.discrepancy?} class="badge badge-error whitespace-nowrap">
                  Selisih
                </span>
              </div>
              <p class="text-xs text-base-content/70">
                {row.employee.employee_code} · dasar upah {rp(row.wage_base)}
              </p>
              <dl class="mt-2 grid grid-cols-2 gap-1 text-sm">
                <div>
                  Kesehatan kar.
                  <span class="tabular-nums">{rp(row.programs.kesehatan.employee)}</span>
                </div>
                <div>
                  Kesehatan per.
                  <span class="tabular-nums">{rp(row.programs.kesehatan.employer)}</span>
                </div>
                <div>JHT kar. <span class="tabular-nums">{rp(row.programs.jht.employee)}</span></div>
                <div>JHT per. <span class="tabular-nums">{rp(row.programs.jht.employer)}</span></div>
                <div>JP kar. <span class="tabular-nums">{rp(row.programs.jp.employee)}</span></div>
                <div>JP per. <span class="tabular-nums">{rp(row.programs.jp.employer)}</span></div>
                <div>JKK per. <span class="tabular-nums">{rp(row.programs.jkk.employer)}</span></div>
                <div>JKM per. <span class="tabular-nums">{rp(row.programs.jkm.employer)}</span></div>
              </dl>
              <p class="mt-2 text-sm">
                Total karyawan <strong class="tabular-nums">{rp(row.employee_total)}</strong>
                · perusahaan <strong class="tabular-nums">{rp(row.employer_total)}</strong>
                · setor <strong class="tabular-nums">{rp(row.total)}</strong>
              </p>
              <p :if={row.discrepancy?} class="mt-1 text-sm font-medium text-error">
                Selisih vs slip: karyawan {rp(row.diff_employee)},
                perusahaan {rp(row.diff_employer)}.
              </p>
              <p :if={row.note} class="mt-1 text-xs text-base-content/70">{row.note}</p>
            </article>
          </div>

          <div class="hidden overflow-x-auto md:block">
            <table class="table table-sm" id="bpjs-employees-table">
              <thead>
                <tr>
                  <th>Karyawan</th>
                  <th>Status</th>
                  <th>Dasar Upah</th>
                  <th>Kesehatan Kar./Per.</th>
                  <th>JHT Kar./Per.</th>
                  <th>JP Kar./Per.</th>
                  <th>JKK Per.</th>
                  <th>JKM Per.</th>
                  <th>Total Karyawan</th>
                  <th>Total Perusahaan</th>
                  <th>Total Setor</th>
                </tr>
              </thead>
              <tbody>
                <tr
                  :for={row <- @recap.rows}
                  id={"bpjs-row-#{row.employee.id}"}
                  class={row.discrepancy? && "bg-error/10"}
                >
                  <td>
                    <span class="font-medium">{row.employee.name}</span>
                    <span class="block text-xs opacity-70">{row.employee.employee_code}</span>
                    <span :if={row.note} class="block text-xs opacity-70">{row.note}</span>
                    <span :if={row.discrepancy?} class="block text-xs font-medium text-error">
                      Selisih vs slip: karyawan {rp(row.diff_employee)},
                      perusahaan {rp(row.diff_employer)}
                    </span>
                  </td>
                  <td>
                    <span class="badge badge-ghost whitespace-nowrap">
                      {Employee.status_label(row.employee_status)}
                    </span>
                  </td>
                  <td class="tabular-nums">{rp(row.wage_base)}</td>
                  <td class="tabular-nums">
                    {rp(row.programs.kesehatan.employee)} / {rp(row.programs.kesehatan.employer)}
                  </td>
                  <td class="tabular-nums">
                    {rp(row.programs.jht.employee)} / {rp(row.programs.jht.employer)}
                  </td>
                  <td class="tabular-nums">
                    {rp(row.programs.jp.employee)} / {rp(row.programs.jp.employer)}
                  </td>
                  <td class="tabular-nums">{rp(row.programs.jkk.employer)}</td>
                  <td class="tabular-nums">{rp(row.programs.jkm.employer)}</td>
                  <td class="font-medium tabular-nums">{rp(row.employee_total)}</td>
                  <td class="font-medium tabular-nums">{rp(row.employer_total)}</td>
                  <td class="font-medium tabular-nums">{rp(row.total)}</td>
                </tr>
                <tr :if={@recap.rows != []} id="bpjs-row-total" class="font-semibold">
                  <td colspan="8">TOTAL</td>
                  <td class="tabular-nums">{rp(@recap.totals.employee_total)}</td>
                  <td class="tabular-nums">{rp(@recap.totals.employer_total)}</td>
                  <td class="tabular-nums">{rp(@recap.totals.total)}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </section>

        <section id="bpjs-history" class="rounded-box bg-base-200/60 p-4 sm:p-5">
          <h2 class="pb-2 text-lg font-semibold tracking-tight">Riwayat Status Bayar & Audit</h2>
          <p :if={@history == []} id="bpjs-history-empty" class="text-sm">
            Belum ada penandaan terbayar, pembatalan, atau akses bukti untuk periode ini.
          </p>
          <ul class="space-y-1 text-sm">
            <li :for={entry <- @history} id={"bpjs-history-#{entry.id}"}>
              <span class="badge badge-ghost whitespace-nowrap">
                {Bpjs.institution_label(entry.bpjs_recap.institution)}
              </span>
              {Bpjs.RecapHistory.action_label(entry.action)}
              <span :if={entry.detail["paid_on"]}>· tanggal bayar {entry.detail["paid_on"]}</span>
              <span :if={entry.detail["recorded_late"]}>· dicatat susulan</span>
              <span :if={entry.detail["note"]}>· catatan: {entry.detail["note"]}</span>
              <span :if={entry.detail["proof_filename"]}>
                · berkas {entry.detail["proof_filename"]}
              </span>
              <span :if={entry.reason}>· alasan: {entry.reason}</span>
              <span :if={entry.actor}>· oleh {entry.actor.email}</span>
              · {Calendar.strftime(Attendance.to_jakarta(entry.inserted_at), "%d/%m/%Y %H.%M")} WIB
            </li>
          </ul>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
