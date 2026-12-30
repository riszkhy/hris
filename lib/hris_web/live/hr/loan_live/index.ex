defmodule HrisWeb.Hr.LoanLive.Index do
  @moduledoc """
  Panel HR/Finance kasbon (FR-25 Sprint 24): antrean
  pemeriksaan/persetujuan kedua/kesepakatan/siap cair (periksa,
  setujui ubah nominal/tenor beralasan, tolak beralasan,
  cairkan manual berbukti opsional), aktif + sisa, menunggak
  jadwal, batas 50% terpicu, pelunasan dipercepat, penghapusan
  berpersetujuan kedua, penyelesaian keluar, input atas nama,
  konfigurasi batas (kosong = belum dikonfigurasi), daftar
  semua + unduh laporan. Rute `loans.manage`; mutasi
  ditegakkan context. Atasan tidak punya akses kasbon.
  """
  use HrisWeb, :live_view

  import HrisWeb.LoanComponents
  import HrisWeb.ReportExportComponents

  alias Hris.Documents
  alias Hris.Employees
  alias Hris.Loans
  alias Hris.Loans.{Config, Loan}
  alias Hris.Payroll

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:page_title, "Kasbon")
     |> assign(:can_export, Hris.Authorization.can?(user, "reports.export_payroll"))
     |> assign(:status_filter, "")
     |> assign(:disburse_loan_id, nil)
     |> assign(:signature_loan_id, nil)
     |> assign(:payment_loan_id, nil)
     |> assign_config_form()
     |> assign_on_behalf_form()
     |> allow_upload(:disbursement_proof,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: 1,
       max_file_size: Documents.max_bytes()
     )
     |> allow_upload(:signature,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: 1,
       max_file_size: Documents.max_bytes()
     )
     |> allow_upload(:loan_proof,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: 1,
       max_file_size: Documents.max_bytes()
     )
     |> load_all()}
  end

  defp load_all(socket) do
    socket
    |> assign(:queue, Loans.list_queue())
    |> assign(:active, Loans.list_active())
    |> assign(:overdue, Loans.list_overdue())
    |> assign(:capped, Loans.list_capped_installments())
    |> assign(:config, Loans.get_config())
    |> assign(:employees, Employees.list_employees(active: true))
    |> assign(:loans, Loans.list_loans(status: socket.assigns.status_filter))
    |> assign(:panel, Loans.dashboard_panel())
  end

  defp assign_config_form(socket, params \\ nil) do
    config = Loans.get_config()

    defaults = %{
      "max_amount" => config.max_amount && to_string(config.max_amount),
      "max_salary_multiple" =>
        config.max_salary_multiple && Decimal.to_string(config.max_salary_multiple),
      "max_tenor_months" => config.max_tenor_months && to_string(config.max_tenor_months),
      "min_tenure_months" => config.min_tenure_months && to_string(config.min_tenure_months),
      "max_active_loans" => config.max_active_loans && to_string(config.max_active_loans),
      "agreement_mode" => config.agreement_mode
    }

    assign(socket, :config_form, to_form(params || defaults, as: :config))
  end

  defp assign_on_behalf_form(socket, params \\ %{}) do
    defaults = %{
      "employee_id" => "",
      "amount" => "",
      "reason" => "",
      "tenor_months" => "",
      "start_period" => Loans.default_start_period() |> Date.to_iso8601() |> String.slice(0, 7)
    }

    assign(socket, :on_behalf_form, to_form(Map.merge(defaults, params), as: :on_behalf))
  end

  defp with_loan(socket, id, fun) do
    case Loans.get_loan(id) do
      nil -> {:noreply, put_flash(socket, :error, "Kasbon tidak ditemukan.")}
      loan -> fun.(loan)
    end
  end

  defp result(socket, {:ok, _loan}, message) do
    {:noreply, socket |> put_flash(:info, message) |> load_all()}
  end

  defp result(socket, {:error, reason}, _message) do
    {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_all()}
  end

  ## Antrean persetujuan dua orang

  @impl true
  def handle_event("review_loan", %{"loan_id" => id}, socket) do
    user = socket.assigns.current_scope.user

    with_loan(socket, id, fn loan ->
      result(socket, Loans.review_loan(loan, user), "Kasbon diperiksa, menunggu penyetuju kedua.")
    end)
  end

  def handle_event("approve_loan", %{"loan_id" => id} = params, socket) do
    user = socket.assigns.current_scope.user

    with_loan(socket, id, fn loan ->
      result(
        socket,
        Loans.approve_loan(loan, user, params),
        "Kasbon disetujui penyetuju kedua, menunggu kesepakatan karyawan."
      )
    end)
  end

  def handle_event("reject_loan", %{"loan_id" => id, "reason" => reason}, socket) do
    user = socket.assigns.current_scope.user

    with_loan(socket, id, fn loan ->
      result(socket, Loans.reject_loan(loan, user, reason), "Kasbon ditolak beralasan.")
    end)
  end

  def handle_event("cancel_loan", %{"loan_id" => id, "reason" => reason}, socket) do
    user = socket.assigns.current_scope.user

    with_loan(socket, id, fn loan ->
      result(socket, Loans.cancel_loan(loan, user, reason), "Kasbon dibatalkan sebelum cair.")
    end)
  end

  ## Pencairan + tanda tangan atas nama

  def handle_event("select_disburse", %{"id" => id}, socket) do
    {:noreply, assign(socket, :disburse_loan_id, id)}
  end

  def handle_event("disburse_loan", params, socket) do
    user = socket.assigns.current_scope.user

    with_loan(socket, socket.assigns.disburse_loan_id, fn loan ->
      case consume_optional_file(socket, :disbursement_proof) do
        {:ok, file, socket} ->
          case Loans.disburse_loan(loan, user, params, file) do
            {:ok, _loan} ->
              {:noreply,
               socket
               |> put_flash(:info, "Pencairan tercatat, kasbon aktif.")
               |> assign(:disburse_loan_id, nil)
               |> load_all()}

            {:error, reason} ->
              {:noreply, put_flash(socket, :error, error_message(reason))}
          end

        {:error, message, socket} ->
          {:noreply, put_flash(socket, :error, message)}
      end
    end)
  end

  def handle_event("select_signature", %{"id" => id}, socket) do
    {:noreply, assign(socket, :signature_loan_id, id)}
  end

  def handle_event("upload_signature", _params, socket) do
    user = socket.assigns.current_scope.user

    with_loan(socket, socket.assigns.signature_loan_id, fn loan ->
      case consume_optional_file(socket, :signature) do
        {:ok, file, socket} ->
          case Loans.upload_signature(loan, user, file) do
            {:ok, _loan} ->
              {:noreply,
               socket
               |> put_flash(:info, "Tanda tangan terunggah dan terarsip.")
               |> assign(:signature_loan_id, nil)
               |> load_all()}

            {:error, reason} ->
              {:noreply, put_flash(socket, :error, error_message(reason))}
          end

        {:error, message, socket} ->
          {:noreply, put_flash(socket, :error, message)}
      end
    end)
  end

  ## Aktif: pelunasan, penghapusan, penyelesaian keluar

  def handle_event("select_payment", %{"id" => id}, socket) do
    {:noreply, assign(socket, :payment_loan_id, id)}
  end

  def handle_event("record_payment", params, socket) do
    user = socket.assigns.current_scope.user

    with_loan(socket, socket.assigns.payment_loan_id, fn loan ->
      case consume_optional_file(socket, :loan_proof) do
        {:ok, file, socket} ->
          case Loans.record_external_payment(loan, user, params, file) do
            {:ok, updated} ->
              message =
                if updated.status == "lunas",
                  do: "Pembayaran tercatat. Kasbon lunas.",
                  else: "Pembayaran tercatat, sisa kasbon berkurang."

              {:noreply,
               socket
               |> put_flash(:info, message)
               |> assign(:payment_loan_id, nil)
               |> load_all()}

            {:error, reason} ->
              {:noreply, put_flash(socket, :error, error_message(reason))}
          end

        {:error, message, socket} ->
          {:noreply, put_flash(socket, :error, message)}
      end
    end)
  end

  def handle_event("set_extra", %{"loan_id" => id} = params, socket) do
    user = socket.assigns.current_scope.user

    with_loan(socket, id, fn loan ->
      result(
        socket,
        Loans.set_extra_next(loan, user, params),
        "Potong lebih besar run berikut tercatat (batas 50% tetap berlaku)."
      )
    end)
  end

  def handle_event("request_writeoff", %{"loan_id" => id, "reason" => reason}, socket) do
    user = socket.assigns.current_scope.user

    with_loan(socket, id, fn loan ->
      result(
        socket,
        Loans.request_writeoff(loan, user, reason),
        "Penghapusan diajukan, menunggu persetujuan kedua."
      )
    end)
  end

  def handle_event("approve_writeoff", %{"loan_id" => id}, socket) do
    user = socket.assigns.current_scope.user

    with_loan(socket, id, fn loan ->
      result(socket, Loans.approve_writeoff(loan, user), "Kasbon dihapuskan persetujuan kedua.")
    end)
  end

  def handle_event("cancel_writeoff", %{"loan_id" => id}, socket) do
    user = socket.assigns.current_scope.user

    with_loan(socket, id, fn loan ->
      result(
        socket,
        Loans.cancel_writeoff_request(loan, user),
        "Pengajuan penghapusan dibatalkan."
      )
    end)
  end

  def handle_event("exit_settlement", %{"loan_id" => id} = params, socket) do
    user = socket.assigns.current_scope.user

    with_loan(socket, id, fn loan ->
      result(
        socket,
        Loans.record_exit_settlement(loan, user, params),
        "Penyelesaian sisa kasbon karyawan keluar tercatat."
      )
    end)
  end

  ## Input atas nama + konfigurasi + filter

  def handle_event("validate_on_behalf", %{"on_behalf" => params}, socket) do
    {:noreply, assign_on_behalf_form(socket, params)}
  end

  def handle_event("submit_on_behalf", %{"on_behalf" => params}, socket) do
    user = socket.assigns.current_scope.user
    employee = Enum.find(socket.assigns.employees, &(to_string(&1.id) == params["employee_id"]))

    cond do
      is_nil(employee) ->
        {:noreply, put_flash(socket, :error, "Pilih karyawan terlebih dahulu.")}

      true ->
        case Loans.create_loan(user, employee, params, input_by_hr: true) do
          {:ok, _loan} ->
            {:noreply,
             socket
             |> put_flash(:info, "Kasbon atas nama #{employee.name} terkirim (diinput HR).")
             |> assign_on_behalf_form()
             |> load_all()}

          {:error, reason} ->
            {:noreply,
             socket
             |> put_flash(:error, error_message(reason))
             |> assign_on_behalf_form(params)}
        end
    end
  end

  def handle_event("validate_config", %{"config" => params}, socket) do
    {:noreply, assign_config_form(socket, params)}
  end

  def handle_event("save_config", %{"config" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Loans.update_config(user, params) do
      {:ok, _config} ->
        {:noreply,
         socket
         |> put_flash(:info, "Konfigurasi batas kasbon tersimpan.")
         |> assign_config_form()
         |> load_all()}

      {:error, reason} ->
        {:noreply,
         socket |> put_flash(:error, error_message(reason)) |> assign_config_form(params)}
    end
  end

  def handle_event("filter_status", %{"status" => status}, socket) do
    {:noreply, socket |> assign(:status_filter, status) |> load_all()}
  end

  defp consume_optional_file(socket, upload_name) do
    upload = Map.fetch!(socket.assigns.uploads, upload_name)

    cond do
      upload.entries == [] ->
        {:ok, nil, socket}

      Enum.any?(upload.entries, &(upload_errors(upload, &1) != [])) ->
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

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/kasbon">
      <.header>
        Kasbon Karyawan
        <:subtitle>
          FR-25 — persetujuan dua orang, kesepakatan tertulis, cicilan otomatis
          batas 50% Pasal 65, tanpa bunga. Atasan tidak melihat kasbon bawahan.
        </:subtitle>
        <:actions>
          <.report_export_button
            :if={@can_export}
            id="unduh-laporan-kasbon"
            report="kasbon"
            datasets={[
              {"aktif", "Aktif + sisa"},
              {"potongan", "Potongan per periode"},
              {"menunggak", "Menunggak jadwal"}
            ]}
            pdf_note="PDF hanya aktif + sisa. Tanpa alasan keperluan di semua format."
          />
        </:actions>
      </.header>

      <section class="grid grid-cols-2 gap-3 sm:grid-cols-4" id="loan-strip">
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Menunggu periksa/setujui</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
            {@panel.waiting_review + @panel.waiting_approval}
          </p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Kesepakatan/siap cair</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
            {@panel.waiting_agreement + @panel.ready_to_disburse}
          </p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Aktif + sisa total</p>
          <p class="pt-1 text-lg font-bold text-primary tabular-nums">
            {@panel.active + @panel.overdue} · {Payroll.format_rupiah(@panel.total_outstanding)}
          </p>
        </div>
        <div class="rounded-box bg-base-200/60 p-4">
          <p class="text-sm text-base-content/70">Menunggak / batas 50% menunggu</p>
          <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
            {@panel.overdue} / {@panel.capped_waiting}
          </p>
        </div>
      </section>

      <section id="loan-queue" class="space-y-3">
        <h2 class="font-semibold">Antrean Kasbon</h2>
        <p :if={@queue == []} id="loan-queue-empty" class="text-sm">
          Tidak ada kasbon menunggu.
        </p>
        <.loan_card
          :for={loan <- @queue}
          loan={loan}
          show_employee={true}
          show_history={true}
          id_prefix="queue-loan"
        >
          <:actions>
            <.queue_actions
              loan={loan}
              disburse_loan_id={@disburse_loan_id}
              signature_loan_id={@signature_loan_id}
              uploads={@uploads}
            />
          </:actions>
        </.loan_card>
      </section>

      <section id="active-loans" class="space-y-3">
        <h2 class="font-semibold">Kasbon Aktif + Sisa</h2>
        <p :if={@active == []} id="active-loans-empty" class="text-sm">
          Tidak ada kasbon aktif.
        </p>
        <.loan_card
          :for={loan <- @active}
          loan={loan}
          show_employee={true}
          show_history={true}
          id_prefix="active-loan"
        >
          <:actions>
            <.active_actions
              loan={loan}
              payment_loan_id={@payment_loan_id}
              signature_loan_id={@signature_loan_id}
              uploads={@uploads}
            />
          </:actions>
        </.loan_card>
      </section>

      <section id="capped-installments" class="card bg-base-200 p-4 space-y-2">
        <h2 class="font-semibold">Batas 50% Pasal 65 Terpicu</h2>
        <p class="text-sm opacity-70">
          Cicilan menyusut sampai batas, selisih bergeser periode berikutnya,
          tanpa denda/bunga. Definisi pembayaran upah bruto komponen upah di
          luar reimbursement/THR [konfirmasi HR/ahli].
        </p>
        <p :if={@capped == []} id="capped-empty" class="text-sm">
          Belum ada cicilan yang dikurangi batas 50%.
        </p>
        <ul class="space-y-1 text-sm">
          <li :for={repayment <- @capped} id={"capped-#{repayment.id}"}>
            {repayment.loan.employee.name} · periode gajian {Calendar.strftime(
              repayment.period_payday,
              "%d/%m/%Y"
            )} · jadwal {Payroll.format_rupiah(repayment.planned_amount)} terpotong {Payroll.format_rupiah(
              repayment.amount
            )} · selisih bergeser {Payroll.format_rupiah(repayment.cap_shortfall)} · {Hris.Loans.Repayment.status_label(
              repayment.status
            )}
          </li>
        </ul>
      </section>

      <section id="on-behalf-section" class="card bg-base-200 p-4 space-y-3">
        <h2 class="font-semibold">Input Kasbon Atas Nama Karyawan</h2>
        <p class="text-sm opacity-70">
          Untuk karyawan tanpa akun; ditandai diinput HR, persetujuan dua orang tetap berlaku.
        </p>
        <.form
          for={@on_behalf_form}
          id="on-behalf-form"
          phx-change="validate_on_behalf"
          phx-submit="submit_on_behalf"
          class="space-y-3"
        >
          <label class="form-control">
            <span class="label-text">Karyawan</span>
            <select name="on_behalf[employee_id]" class="select select-bordered min-h-11" required>
              <option value="">Pilih karyawan</option>
              <option
                :for={employee <- @employees}
                value={employee.id}
                selected={to_string(employee.id) == to_string(@on_behalf_form[:employee_id].value)}
              >
                {employee.name} ({employee.employee_code})
              </option>
            </select>
          </label>
          <div class="grid gap-3 sm:grid-cols-3">
            <.input
              field={@on_behalf_form[:amount]}
              type="number"
              label="Nominal (Rp)"
              min="1"
              required
            />
            <.input
              field={@on_behalf_form[:tenor_months]}
              type="number"
              label="Tenor (bulan)"
              min="1"
              required
            />
            <.input field={@on_behalf_form[:start_period]} type="month" label="Mulai potong" required />
          </div>
          <.input
            field={@on_behalf_form[:reason]}
            type="text"
            label="Alasan/keperluan (wajib)"
            required
          />
          <.button id="submit-on-behalf" class="min-h-11">Kirim Kasbon Atas Nama</.button>
        </.form>
      </section>

      <section id="loan-config" class="card bg-base-200 p-4 space-y-3">
        <h2 class="font-semibold">Konfigurasi Batas Kasbon</h2>
        <p :if={Config.unconfigured?(@config)} id="loan-config-unconfigured" class="text-sm">
          Semua batas <strong>belum dikonfigurasi</strong> — kosong tidak dikarang,
          pengajuan dinilai manusia per kasus (OI-81).
        </p>
        <p class="text-sm opacity-70">
          Kosongkan field untuk belum dikonfigurasi. Terisi = pengajuan di atas
          batas ditolak. Tanpa bunga (OI-82). Mode kesepakatan default
          persetujuan aplikasi + arsip ringkasan [konfirmasi HR/ahli OI-83].
        </p>
        <.form
          for={@config_form}
          id="config-form"
          phx-change="validate_config"
          phx-submit="save_config"
          class="grid gap-3 sm:grid-cols-2"
        >
          <.input
            field={@config_form[:max_amount]}
            type="number"
            label="Nominal maks (Rp, kosong = belum diatur)"
            min="1"
          />
          <.input
            field={@config_form[:max_salary_multiple]}
            type="number"
            label="Maks kelipatan gaji pokok (mis. 1.5)"
            min="0"
            step="0.1"
          />
          <.input
            field={@config_form[:max_tenor_months]}
            type="number"
            label="Tenor maks (bulan)"
            min="1"
          />
          <.input
            field={@config_form[:min_tenure_months]}
            type="number"
            label="Masa kerja minimum (bulan)"
            min="0"
          />
          <.input
            field={@config_form[:max_active_loans]}
            type="number"
            label="Maks kasbon aktif bersamaan"
            min="1"
          />
          <label class="form-control">
            <span class="label-text">Kesepakatan tertulis yang wajib</span>
            <select name="config[agreement_mode]" class="select select-bordered min-h-11">
              <option
                :for={mode <- Config.agreement_modes()}
                value={mode}
                selected={mode == @config_form[:agreement_mode].value}
              >
                {Config.agreement_mode_label(mode)}
              </option>
            </select>
          </label>
          <.button id="save-config" class="min-h-11 sm:col-span-2">Simpan Konfigurasi</.button>
        </.form>
      </section>

      <section id="all-loans" class="space-y-3">
        <h2 class="font-semibold">Semua Kasbon</h2>
        <.form
          for={%{}}
          id="loan-status-filter"
          phx-change="filter_status"
          class="flex flex-wrap items-end gap-2"
        >
          <label class="form-control">
            <span class="label-text">Filter status</span>
            <select name="status" class="select select-bordered min-h-11">
              <option value="" selected={@status_filter == ""}>Semua status</option>
              <option
                :for={status <- Loan.statuses()}
                value={status}
                selected={status == @status_filter}
              >
                {Loan.status_label(status)}
              </option>
            </select>
          </label>
        </.form>
        <p :if={@loans == []} id="all-loans-empty" class="text-sm">Tidak ada kasbon.</p>
        <.loan_card
          :for={loan <- @loans}
          loan={loan}
          show_employee={true}
          show_history={true}
          id_prefix="all-loan"
        />
      </section>
    </Layouts.app>
    """
  end

  attr :loan, :map, required: true
  attr :disburse_loan_id, :any, default: nil
  attr :signature_loan_id, :any, default: nil
  attr :uploads, :map, required: true

  defp queue_actions(assigns) do
    ~H"""
    <div class="space-y-3">
      <.form
        :if={@loan.status == "menunggu_pemeriksaan"}
        for={%{}}
        id={"review-loan-form-#{@loan.id}"}
        phx-submit="review_loan"
      >
        <input type="hidden" name="loan_id" value={@loan.id} />
        <.button id={"review-loan-#{@loan.id}"} class="min-h-11">
          Periksa — Teruskan ke Penyetuju Kedua
        </.button>
      </.form>

      <.form
        :if={@loan.status == "menunggu_persetujuan"}
        for={%{}}
        id={"approve-loan-form-#{@loan.id}"}
        phx-submit="approve_loan"
        class="grid gap-2 sm:grid-cols-3"
      >
        <input type="hidden" name="loan_id" value={@loan.id} />
        <label class="form-control">
          <span class="label-text">Nominal disetujui (kosong = diajukan)</span>
          <input type="number" name="approved_amount" min="1" class="input input-bordered min-h-11" />
        </label>
        <label class="form-control">
          <span class="label-text">Tenor disetujui (kosong = diajukan)</span>
          <input
            type="number"
            name="approved_tenor_months"
            min="1"
            class="input input-bordered min-h-11"
          />
        </label>
        <label class="form-control">
          <span class="label-text">Alasan ubah (wajib bila berubah)</span>
          <input type="text" name="change_reason" class="input input-bordered min-h-11" />
        </label>
        <.button id={"approve-loan-#{@loan.id}"} class="min-h-11 sm:col-span-3">
          Setujui Pencairan (Penyetuju Kedua)
        </.button>
      </.form>

      <.form
        :if={@loan.status in ["menunggu_pemeriksaan", "menunggu_persetujuan"]}
        for={%{}}
        id={"reject-loan-form-#{@loan.id}"}
        phx-submit="reject_loan"
        class="flex flex-wrap items-end gap-2"
      >
        <input type="hidden" name="loan_id" value={@loan.id} />
        <label class="form-control grow">
          <span class="label-text">Alasan penolakan (wajib)</span>
          <input type="text" name="reason" class="input input-bordered min-h-11" required />
        </label>
        <.button id={"reject-loan-#{@loan.id}"} class="min-h-11">Tolak</.button>
      </.form>

      <div :if={@loan.status in ["menunggu_kesepakatan", "siap_cair"]} class="space-y-2">
        <p :if={@loan.status == "menunggu_kesepakatan"} class="text-sm">
          Menunggu kesepakatan karyawan
          ({Config.agreement_mode_label(@loan.agreement_mode || "aplikasi")}).
        </p>
        <button
          :if={to_string(@loan.id) != to_string(@signature_loan_id)}
          type="button"
          id={"select-signature-#{@loan.id}"}
          phx-click="select_signature"
          phx-value-id={@loan.id}
          class="btn btn-outline min-h-11"
        >
          Unggah Tanda Tangan Atas Nama
        </button>
        <.form
          :if={to_string(@loan.id) == to_string(@signature_loan_id)}
          for={%{}}
          id={"signature-form-#{@loan.id}"}
          phx-submit="upload_signature"
          class="space-y-2"
        >
          <label class="form-control">
            <span class="label-text">Berkas tanda tangan (foto/PDF maks 10 MB)</span>
            <.live_file_input upload={@uploads.signature} class="file-input min-h-11 w-full" />
          </label>
          <.button id={"upload-signature-#{@loan.id}"} class="min-h-11">
            Simpan Tanda Tangan
          </.button>
        </.form>
      </div>

      <div :if={@loan.status == "siap_cair"} class="space-y-2">
        <button
          :if={to_string(@loan.id) != to_string(@disburse_loan_id)}
          type="button"
          id={"select-disburse-#{@loan.id}"}
          phx-click="select_disburse"
          phx-value-id={@loan.id}
          class="btn btn-primary min-h-11"
        >
          Catat Pencairan
        </button>
        <.form
          :if={to_string(@loan.id) == to_string(@disburse_loan_id)}
          for={%{}}
          id={"disburse-form-#{@loan.id}"}
          phx-submit="disburse_loan"
          class="grid gap-2 sm:grid-cols-2"
        >
          <label class="form-control">
            <span class="label-text">Tanggal cair</span>
            <input
              type="date"
              name="disbursed_on"
              value={Date.to_iso8601(Hris.Attendance.jakarta_today())}
              class="input input-bordered min-h-11"
              required
            />
          </label>
          <label class="form-control">
            <span class="label-text">Metode (transfer/tunai)</span>
            <input
              type="text"
              name="disbursement_method"
              class="input input-bordered min-h-11"
              required
            />
          </label>
          <label class="form-control sm:col-span-2">
            <span class="label-text">Bukti cair (opsional)</span>
            <.live_file_input upload={@uploads.disbursement_proof} class="file-input min-h-11 w-full" />
          </label>
          <.button id={"disburse-loan-#{@loan.id}"} class="min-h-11 sm:col-span-2">
            Simpan Cair — Kasbon Aktif
          </.button>
        </.form>
      </div>

      <.form
        for={%{}}
        id={"cancel-loan-form-#{@loan.id}"}
        phx-submit="cancel_loan"
        class="flex flex-wrap items-end gap-2"
      >
        <input type="hidden" name="loan_id" value={@loan.id} />
        <label class="form-control grow">
          <span class="label-text">Alasan batal sebelum cair (wajib)</span>
          <input type="text" name="reason" class="input input-bordered min-h-11" required />
        </label>
        <.button id={"cancel-loan-#{@loan.id}"} class="min-h-11">Batalkan</.button>
      </.form>
    </div>
    """
  end

  attr :loan, :map, required: true
  attr :payment_loan_id, :any, default: nil
  attr :signature_loan_id, :any, default: nil
  attr :uploads, :map, required: true

  defp active_actions(assigns) do
    ~H"""
    <div class="space-y-3">
      <div>
        <button
          :if={to_string(@loan.id) != to_string(@payment_loan_id)}
          type="button"
          id={"select-payment-#{@loan.id}"}
          phx-click="select_payment"
          phx-value-id={@loan.id}
          class="btn btn-outline min-h-11"
        >
          Catat Pembayaran Luar Slip
        </button>
        <.form
          :if={to_string(@loan.id) == to_string(@payment_loan_id)}
          for={%{}}
          id={"payment-form-#{@loan.id}"}
          phx-submit="record_payment"
          class="grid gap-2 sm:grid-cols-2"
        >
          <label class="form-control">
            <span class="label-text">Nominal bayar (Rp)</span>
            <input type="number" name="amount" min="1" class="input input-bordered min-h-11" required />
          </label>
          <label class="form-control">
            <span class="label-text">Tanggal bayar</span>
            <input
              type="date"
              name="paid_on"
              value={Date.to_iso8601(Hris.Attendance.jakarta_today())}
              class="input input-bordered min-h-11"
              required
            />
          </label>
          <label class="form-control">
            <span class="label-text">Metode (tunai/transfer)</span>
            <input type="text" name="method" class="input input-bordered min-h-11" required />
          </label>
          <label class="form-control">
            <span class="label-text">Bukti bayar (opsional)</span>
            <.live_file_input upload={@uploads.loan_proof} class="file-input min-h-11 w-full" />
          </label>
          <.button id={"record-payment-#{@loan.id}"} class="min-h-11 sm:col-span-2">
            Catat Pembayaran
          </.button>
        </.form>
      </div>

      <.form
        for={%{}}
        id={"extra-form-#{@loan.id}"}
        phx-submit="set_extra"
        class="flex flex-wrap items-end gap-2"
      >
        <input type="hidden" name="loan_id" value={@loan.id} />
        <label class="form-control">
          <span class="label-text">Potong lebih besar run berikut (Rp, 0 = batal)</span>
          <input
            type="number"
            name="extra_next_amount"
            min="0"
            value={@loan.extra_next_amount}
            class="input input-bordered min-h-11"
          />
        </label>
        <label class="form-control grow">
          <span class="label-text">Alasan</span>
          <input type="text" name="extra_next_reason" class="input input-bordered min-h-11" />
        </label>
        <.button id={"set-extra-#{@loan.id}"} class="min-h-11">Simpan</.button>
      </.form>

      <.form
        :if={is_nil(@loan.writeoff_requested_at)}
        for={%{}}
        id={"writeoff-form-#{@loan.id}"}
        phx-submit="request_writeoff"
        class="flex flex-wrap items-end gap-2"
      >
        <input type="hidden" name="loan_id" value={@loan.id} />
        <label class="form-control grow">
          <span class="label-text">Alasan penghapusan (wajib, persetujuan kedua)</span>
          <input type="text" name="reason" class="input input-bordered min-h-11" required />
        </label>
        <.button id={"request-writeoff-#{@loan.id}"} class="min-h-11">Ajukan Penghapusan</.button>
      </.form>

      <div :if={@loan.writeoff_requested_at} class="flex flex-wrap gap-2">
        <.form for={%{}} id={"approve-writeoff-form-#{@loan.id}"} phx-submit="approve_writeoff">
          <input type="hidden" name="loan_id" value={@loan.id} />
          <.button id={"approve-writeoff-#{@loan.id}"} class="min-h-11">
            Setujui Penghapusan (Kedua)
          </.button>
        </.form>
        <.form for={%{}} id={"cancel-writeoff-form-#{@loan.id}"} phx-submit="cancel_writeoff">
          <input type="hidden" name="loan_id" value={@loan.id} />
          <.button id={"cancel-writeoff-#{@loan.id}"} class="min-h-11">
            Batalkan Pengajuan Penghapusan
          </.button>
        </.form>
      </div>

      <.form
        for={%{}}
        id={"exit-settlement-form-#{@loan.id}"}
        phx-submit="exit_settlement"
        class="grid gap-2 sm:grid-cols-2"
      >
        <input type="hidden" name="loan_id" value={@loan.id} />
        <label class="form-control">
          <span class="label-text">Penyelesaian saat karyawan keluar</span>
          <select name="exit_settlement_choice" class="select select-bordered min-h-11" required>
            <option value="">Pilih penyelesaian</option>
            <option
              :for={choice <- Loan.exit_choices()}
              value={choice}
              selected={choice == @loan.exit_settlement_choice}
            >
              {Loan.exit_choice_label(choice)}
            </option>
          </select>
        </label>
        <label class="form-control">
          <span class="label-text">Catatan keputusan (wajib)</span>
          <input
            type="text"
            name="exit_settlement_note"
            value={@loan.exit_settlement_note}
            class="input input-bordered min-h-11"
            required
          />
        </label>
        <p class="text-sm opacity-70 sm:col-span-2">
          Sistem tidak otomatis memotong pesangon/kompensasi; pilihan ini catatan
          keputusan manusia. Dihapuskan tetap butuh persetujuan kedua.
        </p>
        <.button id={"exit-settlement-#{@loan.id}"} class="min-h-11 sm:col-span-2">
          Catat Penyelesaian Keluar
        </.button>
      </.form>
    </div>
    """
  end
end
