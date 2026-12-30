defmodule HrisWeb.KlaimSayaLive do
  @moduledoc """
  Klaim & Kasbon Saya (FR-24/25 Sprint 24): karyawan
  mengajukan reimbursement berbukti wajib + kasbon (nominal,
  alasan hanya loans.manage + pemilik, tenor, usulan mulai
  potong, simulasi jadwal sebelum kirim), daftar/status/sisa
  sendiri, kesepakatan "Saya setuju dipotong", unggah tanda
  tangan, pelunasan dipercepat. Menu gabung Klaim & Kasbon di
  Beranda/Profil/sidebar, bottom nav tetap 6. Atasan tidak
  punya akses kasbon. Hanya data karyawan terhubung akun.
  """
  use HrisWeb, :live_view

  import HrisWeb.LoanComponents, only: [loan_card: 1]
  import HrisWeb.ReimbursementComponents

  alias Hris.Documents
  alias Hris.Loans
  alias Hris.Loans.Loan
  alias Hris.Payroll
  alias Hris.Reimbursements
  alias Hris.Scheduling

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Scheduling.employee_for_user(user.id)

    {:ok,
     socket
     |> assign(:page_title, "Klaim & Kasbon Saya")
     |> assign(:employee, employee)
     |> assign(:categories, Reimbursements.list_categories(active_only: true))
     |> assign_claim_form()
     |> assign_loan_form()
     |> assign(:loan_config, Loans.get_config())
     |> assign(:signature_loan_id, nil)
     |> assign(:payment_loan_id, nil)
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
     |> allow_upload(:receipt,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: 1,
       max_file_size: Documents.max_bytes()
     )
     |> load_claims()
     |> load_loans()}
  end

  defp load_loans(socket) do
    case socket.assigns.employee do
      nil -> assign(socket, :loans, [])
      employee -> assign(socket, :loans, Loans.list_for_employee(employee.id))
    end
  end

  defp assign_loan_form(socket, params \\ %{}) do
    defaults = %{
      "amount" => "",
      "reason" => "",
      "tenor_months" => "",
      "start_period" => Loans.default_start_period() |> Date.to_iso8601() |> String.slice(0, 7)
    }

    form_params = Map.merge(defaults, params)

    socket
    |> assign(:loan_form, to_form(form_params, as: :loan))
    |> assign(:loan_simulation, loan_simulation(form_params))
  end

  # Simulasi jadwal tampil sebelum kirim: nominal per bulan,
  # periode mulai-selesai, sisa sesudah tiap cicilan.
  defp loan_simulation(params) do
    with {amount, ""} <- Integer.parse(to_string(params["amount"] || "")),
         {tenor, ""} <- Integer.parse(to_string(params["tenor_months"] || "")),
         true <- amount > 0 and tenor > 0 and amount >= tenor,
         [year, month] <- String.split(to_string(params["start_period"] || ""), "-"),
         {year, ""} <- Integer.parse(year),
         {month, ""} <- Integer.parse(month),
         true <- month in 1..12 do
      Loans.schedule(amount, tenor, Date.new!(year, month, 25))
    else
      _other -> []
    end
  end

  defp load_claims(socket) do
    case socket.assigns.employee do
      nil -> assign(socket, :claims, [])
      employee -> assign(socket, :claims, Reimbursements.list_for_employee(employee.id))
    end
  end

  defp assign_claim_form(socket, params \\ %{}) do
    defaults = %{
      "category_id" => "",
      "expense_date" => Date.to_iso8601(Hris.Attendance.jakarta_today()),
      "amount" => "",
      "purpose" => ""
    }

    assign(socket, :claim_form, to_form(Map.merge(defaults, params), as: :claim))
  end

  @impl true
  def handle_event("validate_claim", %{"claim" => params}, socket) do
    {:noreply, assign_claim_form(socket, params)}
  end

  def handle_event("submit_claim", %{"claim" => params}, socket) do
    user = socket.assigns.current_scope.user
    employee = socket.assigns.employee

    cond do
      is_nil(employee) ->
        {:noreply, put_flash(socket, :error, "Akun belum terhubung ke data karyawan.")}

      true ->
        case consume_receipt(socket) do
          {:ok, file, socket} ->
            case Reimbursements.create_claim(user, employee, params, file) do
              {:ok, claim} ->
                message =
                  if claim.status == "menunggu_atasan" do
                    "Klaim terkirim, menunggu persetujuan atasan."
                  else
                    "Klaim terkirim, menunggu persetujuan HR."
                  end

                {:noreply,
                 socket
                 |> put_flash(:info, message)
                 |> assign_claim_form()
                 |> load_claims()}

              {:error, reason} ->
                {:noreply,
                 socket
                 |> put_flash(:error, error_message(reason))
                 |> assign_claim_form(params)}
            end

          {:error, message, socket} ->
            {:noreply, socket |> put_flash(:error, message) |> assign_claim_form(params)}
        end
    end
  end

  def handle_event("cancel_claim", %{"claim_id" => id} = params, socket) do
    user = socket.assigns.current_scope.user
    claim = Reimbursements.get_claim(id)

    cond do
      is_nil(claim) ->
        {:noreply, put_flash(socket, :error, "Klaim tidak ditemukan.")}

      true ->
        case Reimbursements.cancel_claim(claim, user, params["reason"]) do
          {:ok, _claim} ->
            {:noreply, socket |> put_flash(:info, "Klaim dibatalkan.") |> load_claims()}

          {:error, reason} ->
            {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_claims()}
        end
    end
  end

  ## Kasbon saya

  def handle_event("validate_loan", %{"loan" => params}, socket) do
    {:noreply, assign_loan_form(socket, params)}
  end

  def handle_event("submit_loan", %{"loan" => params}, socket) do
    user = socket.assigns.current_scope.user
    employee = socket.assigns.employee

    cond do
      is_nil(employee) ->
        {:noreply, put_flash(socket, :error, "Akun belum terhubung ke data karyawan.")}

      true ->
        case Loans.create_loan(user, employee, params) do
          {:ok, _loan} ->
            {:noreply,
             socket
             |> put_flash(
               :info,
               "Kasbon terkirim, menunggu pemeriksaan HR lalu persetujuan kedua. " <>
                 "Atasan tidak melihat alasan/nominal kasbon Anda."
             )
             |> assign_loan_form()
             |> load_loans()}

          {:error, reason} ->
            {:noreply,
             socket
             |> put_flash(:error, HrisWeb.LoanComponents.error_message(reason))
             |> assign_loan_form(params)}
        end
    end
  end

  def handle_event("agree_loan", %{"loan_id" => id}, socket) do
    user = socket.assigns.current_scope.user
    loan = Loans.get_loan(id)

    cond do
      is_nil(loan) ->
        {:noreply, put_flash(socket, :error, "Kasbon tidak ditemukan.")}

      true ->
        case Loans.agree_agreement(loan, user) do
          {:ok, updated} ->
            message =
              if updated.status == "siap_cair" do
                "Kesepakatan tercatat. Kasbon siap dicairkan HR/Finance."
              else
                "Kesepakatan tercatat. Masih menunggu tanda tangan basah sesuai konfigurasi."
              end

            {:noreply, socket |> put_flash(:info, message) |> load_loans()}

          {:error, reason} ->
            {:noreply,
             socket
             |> put_flash(:error, HrisWeb.LoanComponents.error_message(reason))
             |> load_loans()}
        end
    end
  end

  def handle_event("select_signature", %{"id" => id}, socket) do
    {:noreply, assign(socket, :signature_loan_id, id)}
  end

  def handle_event("upload_signature", _params, socket) do
    user = socket.assigns.current_scope.user
    loan = Loans.get_loan(socket.assigns.signature_loan_id)

    cond do
      is_nil(loan) ->
        {:noreply, put_flash(socket, :error, "Kasbon tidak ditemukan.")}

      true ->
        case consume_optional_upload(socket, :signature) do
          {:ok, file, socket} ->
            case Loans.upload_signature(loan, user, file) do
              {:ok, _updated} ->
                {:noreply,
                 socket
                 |> put_flash(:info, "Tanda tangan terunggah dan terarsip.")
                 |> assign(:signature_loan_id, nil)
                 |> load_loans()}

              {:error, reason} ->
                {:noreply,
                 socket |> put_flash(:error, HrisWeb.LoanComponents.error_message(reason))}
            end

          {:error, message, socket} ->
            {:noreply, put_flash(socket, :error, message)}
        end
    end
  end

  def handle_event("cancel_loan", %{"loan_id" => id, "reason" => reason}, socket) do
    user = socket.assigns.current_scope.user
    loan = Loans.get_loan(id)

    cond do
      is_nil(loan) ->
        {:noreply, put_flash(socket, :error, "Kasbon tidak ditemukan.")}

      true ->
        case Loans.cancel_loan(loan, user, reason) do
          {:ok, _loan} ->
            {:noreply, socket |> put_flash(:info, "Kasbon dibatalkan.") |> load_loans()}

          {:error, reason} ->
            {:noreply,
             socket
             |> put_flash(:error, HrisWeb.LoanComponents.error_message(reason))
             |> load_loans()}
        end
    end
  end

  def handle_event("select_payment", %{"id" => id}, socket) do
    {:noreply, assign(socket, :payment_loan_id, id)}
  end

  def handle_event("record_payment", params, socket) do
    user = socket.assigns.current_scope.user
    loan = Loans.get_loan(socket.assigns.payment_loan_id)

    cond do
      is_nil(loan) ->
        {:noreply, put_flash(socket, :error, "Kasbon tidak ditemukan.")}

      true ->
        case consume_optional_upload(socket, :loan_proof) do
          {:ok, file, socket} ->
            case Loans.record_external_payment(loan, user, params, file) do
              {:ok, updated} ->
                message =
                  if updated.status == "lunas" do
                    "Pembayaran tercatat. Kasbon lunas."
                  else
                    "Pembayaran tercatat, sisa kasbon berkurang."
                  end

                {:noreply,
                 socket
                 |> put_flash(:info, message)
                 |> assign(:payment_loan_id, nil)
                 |> load_loans()}

              {:error, reason} ->
                {:noreply,
                 socket |> put_flash(:error, HrisWeb.LoanComponents.error_message(reason))}
            end

          {:error, message, socket} ->
            {:noreply, put_flash(socket, :error, message)}
        end
    end
  end

  def handle_event("set_extra", %{"loan_id" => id} = params, socket) do
    user = socket.assigns.current_scope.user
    loan = Loans.get_loan(id)

    cond do
      is_nil(loan) ->
        {:noreply, put_flash(socket, :error, "Kasbon tidak ditemukan.")}

      true ->
        case Loans.set_extra_next(loan, user, params) do
          {:ok, _loan} ->
            {:noreply,
             socket
             |> put_flash(
               :info,
               "Potong lebih besar run berikut tercatat (batas 50% tetap berlaku)."
             )
             |> load_loans()}

          {:error, reason} ->
            {:noreply,
             socket
             |> put_flash(:error, HrisWeb.LoanComponents.error_message(reason))
             |> load_loans()}
        end
    end
  end

  defp consume_optional_upload(socket, upload_name) do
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

  defp consume_receipt(socket) do
    upload = socket.assigns.uploads.receipt

    cond do
      upload.entries == [] ->
        {:ok, nil, socket}

      Enum.any?(upload.entries, &(upload_errors(upload, &1) != [])) ->
        {:error, "Berkas bukti tidak valid: jpg/png/webp atau PDF, maks 10 MB.", socket}

      true ->
        [file] =
          consume_uploaded_entries(socket, :receipt, fn %{path: path}, entry ->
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
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/klaim-saya">
      <.header>
        Klaim & Kasbon Saya
        <:subtitle>
          FR-24/25 — reimbursement berbukti struk dan kasbon tanpa bunga;
          alasan/nominal kasbon hanya HR/Finance (loans.manage) + Anda,
          atasan tidak melihat.
        </:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi klaim belum bisa
          diajukan. Hubungi HR untuk menghubungkan akun ini.
        </p>
      </div>

      <div :if={@employee} class="space-y-6">
        <.storage_banner />
        <p class="text-sm opacity-70">
          Menu gabung Klaim & Kasbon; navigasi bawah tetap 6 menu.
        </p>

        <section class="grid grid-cols-3 gap-3" id="claim-strip">
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Menunggu</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {Enum.count(@claims, &(&1.status in ["menunggu_atasan", "menunggu_hr"]))}
            </p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Disetujui belum cair</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {Enum.count(@claims, &(&1.status == "disetujui"))}
            </p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Cair</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {Enum.count(@claims, &(&1.status == "cair"))}
            </p>
          </div>
        </section>

        <section id="claim-form-section" class="card bg-base-200 p-4 space-y-3">
          <h2 class="font-semibold">Ajukan Reimbursement</h2>
          <p class="text-sm opacity-70">
            Bukti struk wajib (foto/PDF maks 10 MB). Tanggal pengeluaran tidak
            boleh masa depan, backdate maks 60 hari. Struk yang sama persis
            tidak bisa diajukan dua kali.
          </p>
          <.form
            for={@claim_form}
            id="claim-form"
            phx-change="validate_claim"
            phx-submit="submit_claim"
            class="space-y-3"
          >
            <label class="form-control">
              <span class="label-text">Kategori</span>
              <select name="claim[category_id]" class="select select-bordered min-h-11" required>
                <option value="">Pilih kategori</option>
                <option
                  :for={category <- @categories}
                  value={category.id}
                  selected={to_string(category.id) == to_string(@claim_form[:category_id].value)}
                >
                  {category.name}
                </option>
              </select>
            </label>
            <div class="grid gap-3 sm:grid-cols-2">
              <.input
                field={@claim_form[:expense_date]}
                type="date"
                label="Tanggal pengeluaran"
                required
              />
              <.input
                field={@claim_form[:amount]}
                type="number"
                label="Nominal (Rp)"
                min="1"
                required
              />
            </div>
            <.input field={@claim_form[:purpose]} type="text" label="Keperluan" required />
            <label class="form-control">
              <span class="label-text">Bukti struk (wajib)</span>
              <.live_file_input upload={@uploads.receipt} class="file-input min-h-11 w-full" />
            </label>
            <.button id="submit-claim" class="min-h-11 w-full sm:w-auto">Kirim Klaim</.button>
          </.form>
        </section>

        <section class="grid grid-cols-3 gap-3" id="loan-strip">
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Kasbon menunggu</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {Enum.count(@loans, &(&1.status in Loan.waiting_statuses()))}
            </p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Kasbon aktif</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {Enum.count(@loans, &(&1.status in Loan.active_statuses()))}
            </p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Total sisa kasbon</p>
            <p class="pt-1 text-lg font-bold text-primary tabular-nums" id="my-loan-outstanding">
              {Payroll.format_rupiah(
                @loans
                |> Enum.filter(&(&1.status in Loan.active_statuses()))
                |> Enum.map(& &1.outstanding_amount)
                |> Enum.sum()
              )}
            </p>
          </div>
        </section>

        <section id="loan-form-section" class="card bg-base-200 p-4 space-y-3">
          <h2 class="font-semibold">Ajukan Kasbon</h2>
          <p class="text-sm opacity-70">
            Tanpa bunga. Cicilan rata dipotong lewat slip gaji, sisa pembulatan
            di cicilan terakhir, tunduk batas 50% PP 36/2021 Pasal 65.
            Persetujuan dua orang: HR memeriksa, loans.manage kedua menyetujui cair.
          </p>
          <p
            :if={Hris.Loans.Config.unconfigured?(@loan_config)}
            id="loan-config-unconfigured"
            class="text-sm"
          >
            Batas kasbon <strong>belum dikonfigurasi</strong> HR (nominal maks,
            kelipatan gaji pokok, tenor maks, masa kerja minimum, maks aktif
            bersamaan kosong) — pengajuan dinilai manusia per kasus.
          </p>
          <ul
            :if={not Hris.Loans.Config.unconfigured?(@loan_config)}
            id="loan-config-limits"
            class="list-disc ps-5 text-sm"
          >
            <li :if={@loan_config.max_amount}>
              Nominal maks {Payroll.format_rupiah(@loan_config.max_amount)}
            </li>
            <li :if={@loan_config.max_salary_multiple}>
              Maks {Decimal.to_string(@loan_config.max_salary_multiple)}x gaji pokok
            </li>
            <li :if={@loan_config.max_tenor_months}>
              Tenor maks {@loan_config.max_tenor_months} bulan
            </li>
            <li :if={@loan_config.min_tenure_months}>
              Masa kerja minimum {@loan_config.min_tenure_months} bulan
            </li>
            <li :if={@loan_config.max_active_loans}>
              Maks {@loan_config.max_active_loans} kasbon aktif bersamaan
            </li>
          </ul>
          <.form
            for={@loan_form}
            id="loan-form"
            phx-change="validate_loan"
            phx-submit="submit_loan"
            class="space-y-3"
          >
            <div class="grid gap-3 sm:grid-cols-3">
              <.input
                field={@loan_form[:amount]}
                type="number"
                label="Nominal (Rp)"
                min="1"
                required
              />
              <.input
                field={@loan_form[:tenor_months]}
                type="number"
                label="Tenor (bulan)"
                min="1"
                required
              />
              <.input
                field={@loan_form[:start_period]}
                type="month"
                label="Usulan mulai potong (periode gajian)"
                required
              />
            </div>
            <.input
              field={@loan_form[:reason]}
              type="text"
              label="Alasan/keperluan (wajib, hanya HR/Finance + Anda)"
              required
            />
            <div :if={@loan_simulation != []} id="loan-simulation" class="rounded-box bg-base-100 p-3">
              <p class="text-sm font-semibold">Simulasi jadwal cicilan</p>
              <ul class="space-y-1 text-sm">
                <li :for={row <- @loan_simulation} class="tabular-nums">
                  Cicilan ke-{row.number} · periode gajian {Calendar.strftime(row.period, "%d/%m/%Y")} · {Payroll.format_rupiah(
                    row.amount
                  )} · sisa sesudahnya {Payroll.format_rupiah(row.remaining_after)}
                </li>
              </ul>
            </div>
            <.button id="submit-loan" class="min-h-11 w-full sm:w-auto">Kirim Pengajuan Kasbon</.button>
          </.form>
        </section>

        <section id="my-loans" class="space-y-3">
          <h2 class="font-semibold">Kasbon Saya</h2>
          <p :if={@loans == []} id="my-loans-empty" class="text-sm">
            Belum ada pengajuan kasbon.
          </p>
          <.loan_card :for={loan <- @loans} loan={loan} show_history={true}>
            <:actions>
              <div class="space-y-3">
                <.form
                  :if={
                    loan.status in ["menunggu_kesepakatan", "siap_cair"] &&
                      is_nil(loan.agreement_agreed_at)
                  }
                  for={%{}}
                  id={"agree-loan-form-#{loan.id}"}
                  phx-submit="agree_loan"
                >
                  <input type="hidden" name="loan_id" value={loan.id} />
                  <p class="pb-2 text-sm">
                    Baca ringkasan kesepakatan, lalu tekan persetujuan pemotongan
                    cicilan dari slip gaji (tercatat siapa/kapan).
                  </p>
                  <.button id={"agree-loan-#{loan.id}"} class="min-h-11">
                    Saya setuju dipotong
                  </.button>
                </.form>

                <div :if={
                  loan.status in ["menunggu_kesepakatan", "siap_cair", "aktif", "menunggak_jadwal"]
                }>
                  <button
                    :if={to_string(loan.id) != to_string(@signature_loan_id)}
                    type="button"
                    id={"select-signature-#{loan.id}"}
                    phx-click="select_signature"
                    phx-value-id={loan.id}
                    class="btn btn-outline min-h-11"
                  >
                    Unggah Tanda Tangan
                  </button>
                  <.form
                    :if={to_string(loan.id) == to_string(@signature_loan_id)}
                    for={%{}}
                    id={"signature-form-#{loan.id}"}
                    phx-submit="upload_signature"
                    class="space-y-2"
                  >
                    <label class="form-control">
                      <span class="label-text">Berkas tanda tangan (foto/PDF maks 10 MB)</span>
                      <.live_file_input
                        upload={@uploads.signature}
                        class="file-input min-h-11 w-full"
                      />
                    </label>
                    <.button id={"upload-signature-#{loan.id}"} class="min-h-11">
                      Simpan Tanda Tangan
                    </.button>
                  </.form>
                </div>

                <.form
                  :if={loan.status in Loan.waiting_statuses()}
                  for={%{}}
                  id={"cancel-loan-form-#{loan.id}"}
                  phx-submit="cancel_loan"
                  class="flex flex-wrap items-end gap-2"
                >
                  <input type="hidden" name="loan_id" value={loan.id} />
                  <label class="form-control grow">
                    <span class="label-text">Alasan batal (wajib, sebelum cair)</span>
                    <input type="text" name="reason" class="input input-bordered min-h-11" required />
                  </label>
                  <.button id={"cancel-loan-#{loan.id}"} class="min-h-11">Batalkan Kasbon</.button>
                </.form>

                <div :if={loan.status in Loan.active_statuses()} class="space-y-3">
                  <button
                    :if={to_string(loan.id) != to_string(@payment_loan_id)}
                    type="button"
                    id={"select-payment-#{loan.id}"}
                    phx-click="select_payment"
                    phx-value-id={loan.id}
                    class="btn btn-outline min-h-11"
                  >
                    Bayar di Luar Slip (Pelunasan Dipercepat)
                  </button>
                  <.form
                    :if={to_string(loan.id) == to_string(@payment_loan_id)}
                    for={%{}}
                    id={"payment-form-#{loan.id}"}
                    phx-submit="record_payment"
                    class="grid gap-2 sm:grid-cols-2"
                  >
                    <label class="form-control">
                      <span class="label-text">Nominal bayar (Rp)</span>
                      <input
                        type="number"
                        name="amount"
                        min="1"
                        class="input input-bordered min-h-11"
                        required
                      />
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
                      <.live_file_input
                        upload={@uploads.loan_proof}
                        class="file-input min-h-11 w-full"
                      />
                    </label>
                    <.button id={"record-payment-#{loan.id}"} class="min-h-11 sm:col-span-2">
                      Catat Pembayaran
                    </.button>
                  </.form>

                  <.form
                    for={%{}}
                    id={"extra-form-#{loan.id}"}
                    phx-submit="set_extra"
                    class="flex flex-wrap items-end gap-2"
                  >
                    <input type="hidden" name="loan_id" value={loan.id} />
                    <label class="form-control">
                      <span class="label-text">Potong lebih besar run berikut (Rp, 0 = batal)</span>
                      <input
                        type="number"
                        name="extra_next_amount"
                        min="0"
                        value={loan.extra_next_amount}
                        class="input input-bordered min-h-11"
                      />
                    </label>
                    <label class="form-control grow">
                      <span class="label-text">Alasan</span>
                      <input
                        type="text"
                        name="extra_next_reason"
                        class="input input-bordered min-h-11"
                      />
                    </label>
                    <.button id={"set-extra-#{loan.id}"} class="min-h-11">Simpan</.button>
                  </.form>
                </div>
              </div>
            </:actions>
          </.loan_card>
        </section>

        <section id="my-claims" class="space-y-3">
          <h2 class="font-semibold">Klaim Saya</h2>
          <p :if={@claims == []} id="my-claims-empty" class="text-sm">
            Belum ada klaim reimbursement.
          </p>
          <.claim_card :for={claim <- @claims} claim={claim} show_history={true}>
            <:actions :if={claim.status in ["menunggu_atasan", "menunggu_hr"]}>
              <.form
                for={%{}}
                id={"cancel-claim-form-#{claim.id}"}
                phx-submit="cancel_claim"
                class="flex flex-wrap items-end gap-2"
              >
                <input type="hidden" name="claim_id" value={claim.id} />
                <label class="form-control grow">
                  <span class="label-text">Alasan batal (opsional)</span>
                  <input type="text" name="reason" class="input input-bordered min-h-11" />
                </label>
                <.button id={"cancel-claim-#{claim.id}"} class="min-h-11">Batalkan Klaim</.button>
              </.form>
            </:actions>
          </.claim_card>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
