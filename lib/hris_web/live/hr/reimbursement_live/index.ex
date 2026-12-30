defmodule HrisWeb.Hr.ReimbursementLive.Index do
  @moduledoc """
  Panel HR reimbursement (FR-24 Sprint 24): antrean tahap HR
  (setujui penuh/sebagian beralasan + jalur cair, tolak
  beralasan), belum cair (transfer manual berbukti opsional),
  input atas nama karyawan tanpa akun, konfigurasi kategori,
  daftar semua klaim + unduh laporan. Rute
  `reimbursement.manage`; mutasi ditegakkan context.
  """
  use HrisWeb, :live_view

  import HrisWeb.ReimbursementComponents
  import HrisWeb.ReportExportComponents

  alias Hris.Documents
  alias Hris.Employees
  alias Hris.Reimbursements
  alias Hris.Reimbursements.Claim

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user

    {:ok,
     socket
     |> assign(:page_title, "Reimbursement")
     |> assign(:can_export, Hris.Authorization.can?(user, "reports.export_payroll"))
     |> assign(:status_filter, "")
     |> assign(:editing_category_id, nil)
     |> assign(:manual_payout_claim_id, nil)
     |> assign_category_form()
     |> assign_on_behalf_form()
     |> assign_manual_payout_form()
     |> allow_upload(:on_behalf_receipt,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: 1,
       max_file_size: Documents.max_bytes()
     )
     |> allow_upload(:transfer_proof,
       accept: ~w(.jpg .jpeg .png .webp .pdf),
       max_entries: 1,
       max_file_size: Documents.max_bytes()
     )
     |> load_all()}
  end

  defp load_all(socket) do
    queue = Reimbursements.list_hr_queue()
    unpaid = Reimbursements.list_unpaid()

    socket
    |> assign(:queue, queue)
    |> assign(:unpaid, unpaid)
    |> assign(
      :duplicate_counts,
      Reimbursements.duplicate_counts(queue ++ unpaid)
    )
    |> assign(:categories, Reimbursements.list_categories())
    |> assign(:employees, Employees.list_employees(active: true))
    |> assign(
      :claims,
      Reimbursements.list_claims(status: socket.assigns.status_filter)
    )
    |> assign(:panel, Reimbursements.dashboard_panel())
  end

  defp assign_category_form(socket, params \\ %{}) do
    defaults = %{
      "name" => "",
      "active" => "true",
      "max_per_claim" => "",
      "max_per_month" => "",
      "taxable" => "false",
      "requires_supervisor" => "true"
    }

    assign(socket, :category_form, to_form(Map.merge(defaults, params), as: :category))
  end

  defp assign_on_behalf_form(socket, params \\ %{}) do
    defaults = %{
      "employee_id" => "",
      "category_id" => "",
      "expense_date" => Date.to_iso8601(Hris.Attendance.jakarta_today()),
      "amount" => "",
      "purpose" => ""
    }

    assign(socket, :on_behalf_form, to_form(Map.merge(defaults, params), as: :on_behalf))
  end

  defp assign_manual_payout_form(socket, params \\ %{}) do
    defaults = %{
      "paid_on" => Date.to_iso8601(Hris.Attendance.jakarta_today()),
      "payout_note" => ""
    }

    assign(
      socket,
      :manual_payout_form,
      to_form(Map.merge(defaults, params), as: :manual_payout)
    )
  end

  ## Antrean HR

  @impl true
  def handle_event("approve_hr", %{"claim_id" => id} = params, socket) do
    user = socket.assigns.current_scope.user
    claim = Reimbursements.get_claim(id)

    cond do
      is_nil(claim) ->
        {:noreply, put_flash(socket, :error, "Klaim tidak ditemukan.")}

      true ->
        attrs = %{
          "approved_amount" => params["approved_amount"],
          "partial_reason" => params["partial_reason"],
          "payout_method" => params["payout_method"]
        }

        case Reimbursements.approve_hr(claim, user, attrs) do
          {:ok, updated} ->
            message =
              if updated.payout_method == "transfer_manual" do
                "Klaim disetujui, menunggu pencairan transfer manual."
              else
                "Klaim disetujui, cair via run payroll berikutnya yang memuat karyawan."
              end

            {:noreply, socket |> put_flash(:info, message) |> load_all()}

          {:error, reason} ->
            {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_all()}
        end
    end
  end

  def handle_event("reject_hr", %{"claim_id" => id, "rejection_reason" => reason}, socket) do
    user = socket.assigns.current_scope.user
    claim = Reimbursements.get_claim(id)

    cond do
      is_nil(claim) ->
        {:noreply, put_flash(socket, :error, "Klaim tidak ditemukan.")}

      true ->
        case Reimbursements.reject_hr(claim, user, reason) do
          {:ok, _claim} ->
            {:noreply,
             socket |> put_flash(:info, "Klaim ditolak dengan alasan tercatat.") |> load_all()}

          {:error, reason} ->
            {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_all()}
        end
    end
  end

  ## Cair transfer manual

  def handle_event("select_manual_payout", %{"id" => id}, socket) do
    {:noreply,
     socket
     |> assign(:manual_payout_claim_id, id)
     |> assign_manual_payout_form()}
  end

  def handle_event("cancel_manual_payout", _params, socket) do
    {:noreply, assign(socket, :manual_payout_claim_id, nil)}
  end

  def handle_event("mark_paid_manual", %{"manual_payout" => params}, socket) do
    user = socket.assigns.current_scope.user
    claim = Reimbursements.get_claim(socket.assigns.manual_payout_claim_id)

    cond do
      is_nil(claim) ->
        {:noreply, put_flash(socket, :error, "Klaim tidak ditemukan.")}

      true ->
        case consume_optional_file(socket, :transfer_proof) do
          {:ok, file, socket} ->
            case Reimbursements.mark_paid_manual(claim, user, params, file) do
              {:ok, _claim} ->
                {:noreply,
                 socket
                 |> put_flash(:info, "Klaim ditandai cair via transfer manual.")
                 |> assign(:manual_payout_claim_id, nil)
                 |> load_all()}

              {:error, reason} ->
                {:noreply,
                 socket
                 |> put_flash(:error, error_message(reason))
                 |> assign_manual_payout_form(params)}
            end

          {:error, message, socket} ->
            {:noreply, socket |> put_flash(:error, message) |> assign_manual_payout_form(params)}
        end
    end
  end

  ## Input atas nama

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
        case consume_optional_file(socket, :on_behalf_receipt) do
          {:ok, file, socket} ->
            case Reimbursements.create_claim(user, employee, params, file, input_by_hr: true) do
              {:ok, _claim} ->
                {:noreply,
                 socket
                 |> put_flash(
                   :info,
                   "Klaim atas nama #{employee.name} terkirim (ditandai diinput HR)."
                 )
                 |> assign_on_behalf_form()
                 |> load_all()}

              {:error, reason} ->
                {:noreply,
                 socket
                 |> put_flash(:error, error_message(reason))
                 |> assign_on_behalf_form(params)}
            end

          {:error, message, socket} ->
            {:noreply, socket |> put_flash(:error, message) |> assign_on_behalf_form(params)}
        end
    end
  end

  ## Kategori

  def handle_event("validate_category", %{"category" => params}, socket) do
    {:noreply, assign_category_form(socket, params)}
  end

  def handle_event("save_category", %{"category" => params}, socket) do
    user = socket.assigns.current_scope.user

    result =
      case socket.assigns.editing_category_id do
        nil ->
          Reimbursements.create_category(user, params)

        id ->
          case Reimbursements.get_category(id) do
            nil -> {:error, :category_not_found}
            category -> Reimbursements.update_category(user, category, params)
          end
      end

    case result do
      {:ok, category} ->
        {:noreply,
         socket
         |> put_flash(:info, "Kategori #{category.name} tersimpan.")
         |> assign(:editing_category_id, nil)
         |> assign_category_form()
         |> load_all()}

      {:error, reason} ->
        {:noreply,
         socket |> put_flash(:error, error_message(reason)) |> assign_category_form(params)}
    end
  end

  def handle_event("edit_category", %{"id" => id}, socket) do
    case Reimbursements.get_category(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Kategori tidak ditemukan.")}

      category ->
        {:noreply,
         socket
         |> assign(:editing_category_id, category.id)
         |> assign_category_form(%{
           "name" => category.name,
           "active" => to_string(category.active),
           "max_per_claim" => category.max_per_claim && to_string(category.max_per_claim),
           "max_per_month" => category.max_per_month && to_string(category.max_per_month),
           "taxable" => to_string(category.taxable),
           "requires_supervisor" => to_string(category.requires_supervisor)
         })}
    end
  end

  def handle_event("cancel_edit_category", _params, socket) do
    {:noreply, socket |> assign(:editing_category_id, nil) |> assign_category_form()}
  end

  def handle_event("delete_category", %{"id" => id}, socket) do
    user = socket.assigns.current_scope.user

    case Reimbursements.get_category(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Kategori tidak ditemukan.")}

      category ->
        case Reimbursements.delete_category(user, category) do
          {:ok, _category} ->
            {:noreply, socket |> put_flash(:info, "Kategori dihapus.") |> load_all()}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, error_message(reason))}
        end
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
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/reimbursement">
      <.header>
        Reimbursement
        <:subtitle>
          FR-24 — antrean HR, belum cair, kategori, dan laporan. Cair default
          via payroll; transfer manual pilihan per klaim.
        </:subtitle>
        <:actions>
          <.report_export_button
            :if={@can_export}
            id="unduh-laporan-reimbursement"
            report="reimbursement"
            params={%{}}
            datasets={[
              {"klaim", "Per Klaim"},
              {"kategori", "Per Kategori"},
              {"karyawan", "Per Karyawan"}
            ]}
            pdf_note="PDF ringkasan per kategori + per karyawan saja. Tanpa keperluan detail dan tanpa bukti struk."
          />
        </:actions>
      </.header>

      <div class="space-y-6">
        <.storage_banner />

        <section class="grid grid-cols-2 gap-3 sm:grid-cols-4" id="reimbursement-strip">
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Menunggu atasan</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {@panel.waiting_supervisor}
            </p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Menunggu HR</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{@panel.waiting_hr}</p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Belum cair via payroll</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">{@panel.unpaid_payroll}</p>
          </div>
          <div class="rounded-box bg-base-200/60 p-4">
            <p class="text-sm text-base-content/70">Belum cair transfer</p>
            <p class="pt-1 text-2xl font-bold text-primary tabular-nums">
              {@panel.unpaid_transfer}
            </p>
          </div>
        </section>

        <section id="hr-claim-queue" class="space-y-3">
          <h2 class="font-semibold">Antrean HR ({length(@queue)})</h2>
          <p :if={@queue == []} id="hr-claim-queue-empty" class="text-sm">
            Tidak ada klaim menunggu persetujuan HR.
          </p>
          <.claim_card
            :for={claim <- @queue}
            claim={claim}
            id_prefix="queue-claim"
            show_employee={true}
            show_history={true}
            duplicate_count={Map.get(@duplicate_counts, claim.id, 0)}
          >
            <:actions>
              <.form
                for={%{}}
                id={"approve-hr-form-#{claim.id}"}
                phx-submit="approve_hr"
                class="space-y-3"
              >
                <input type="hidden" name="claim_id" value={claim.id} />
                <div class="grid gap-3 sm:grid-cols-3">
                  <label class="form-control">
                    <span class="label-text">Nominal disetujui (kosong = penuh)</span>
                    <input
                      type="number"
                      name="approved_amount"
                      min="1"
                      max={claim.amount}
                      class="input input-bordered min-h-11"
                    />
                  </label>
                  <label class="form-control">
                    <span class="label-text">Alasan setujui sebagian</span>
                    <input
                      type="text"
                      name="partial_reason"
                      class="input input-bordered min-h-11"
                    />
                  </label>
                  <label class="form-control">
                    <span class="label-text">Jalur cair</span>
                    <select name="payout_method" class="select select-bordered min-h-11">
                      <option value="payroll" selected>Via payroll berikutnya</option>
                      <option value="transfer_manual">Transfer manual</option>
                    </select>
                  </label>
                </div>
                <.button id={"approve-hr-#{claim.id}"} class="min-h-11">Setujui Klaim</.button>
              </.form>
              <.form
                for={%{}}
                id={"reject-hr-form-#{claim.id}"}
                phx-submit="reject_hr"
                class="flex flex-wrap items-end gap-2"
              >
                <input type="hidden" name="claim_id" value={claim.id} />
                <label class="form-control grow">
                  <span class="label-text">Alasan penolakan</span>
                  <input
                    type="text"
                    name="rejection_reason"
                    class="input input-bordered min-h-11"
                    required
                  />
                </label>
                <.button id={"reject-hr-#{claim.id}"} class="min-h-11">Tolak</.button>
              </.form>
            </:actions>
          </.claim_card>
        </section>

        <section id="unpaid-claims" class="space-y-3">
          <h2 class="font-semibold">Disetujui Belum Cair ({length(@unpaid)})</h2>
          <p :if={@unpaid == []} id="unpaid-claims-empty" class="text-sm">
            Tidak ada klaim disetujui yang belum cair.
          </p>
          <.claim_card
            :for={claim <- @unpaid}
            claim={claim}
            id_prefix="unpaid-claim"
            show_employee={true}
            show_history={true}
            duplicate_count={Map.get(@duplicate_counts, claim.id, 0)}
          >
            <:actions :if={claim.payout_method == "transfer_manual"}>
              <.button
                :if={to_string(claim.id) != to_string(@manual_payout_claim_id)}
                id={"select-manual-payout-#{claim.id}"}
                phx-click="select_manual_payout"
                phx-value-id={claim.id}
                class="min-h-11"
              >
                Tandai Cair Transfer
              </.button>
              <.form
                :if={to_string(claim.id) == to_string(@manual_payout_claim_id)}
                for={@manual_payout_form}
                id={"manual-payout-form-#{claim.id}"}
                phx-submit="mark_paid_manual"
                class="space-y-3"
              >
                <div class="grid gap-3 sm:grid-cols-2">
                  <.input
                    field={@manual_payout_form[:paid_on]}
                    type="date"
                    label="Tanggal cair"
                    required
                  />
                  <.input
                    field={@manual_payout_form[:payout_note]}
                    type="text"
                    label="Metode transfer"
                    required
                  />
                </div>
                <label class="form-control">
                  <span class="label-text">Bukti transfer (opsional)</span>
                  <.live_file_input
                    upload={@uploads.transfer_proof}
                    class="file-input min-h-11 w-full"
                  />
                </label>
                <div class="flex flex-wrap gap-2">
                  <.button id={"mark-paid-manual-#{claim.id}"} class="min-h-11">Simpan Cair</.button>
                  <button
                    type="button"
                    id={"cancel-manual-payout-#{claim.id}"}
                    phx-click="cancel_manual_payout"
                    class="btn btn-ghost min-h-11"
                  >
                    Batal
                  </button>
                </div>
              </.form>
            </:actions>
          </.claim_card>
        </section>

        <section id="on-behalf-section" class="card bg-base-200 p-4 space-y-3">
          <h2 class="font-semibold">Input Klaim Atas Nama Karyawan</h2>
          <p class="text-sm opacity-70">
            Untuk karyawan tanpa akun. Ditandai "diinput HR atas nama"; bukti
            tetap wajib dan alur persetujuan sama.
          </p>
          <.form
            for={@on_behalf_form}
            id="on-behalf-form"
            phx-change="validate_on_behalf"
            phx-submit="submit_on_behalf"
            class="space-y-3"
          >
            <div class="grid gap-3 sm:grid-cols-2">
              <label class="form-control">
                <span class="label-text">Karyawan</span>
                <select name="on_behalf[employee_id]" class="select select-bordered min-h-11" required>
                  <option value="">Pilih karyawan</option>
                  <option
                    :for={employee <- @employees}
                    value={employee.id}
                    selected={
                      to_string(employee.id) == to_string(@on_behalf_form[:employee_id].value)
                    }
                  >
                    {employee.name} ({employee.employee_code})
                  </option>
                </select>
              </label>
              <label class="form-control">
                <span class="label-text">Kategori</span>
                <select name="on_behalf[category_id]" class="select select-bordered min-h-11" required>
                  <option value="">Pilih kategori</option>
                  <option
                    :for={category <- Enum.filter(@categories, & &1.active)}
                    value={category.id}
                    selected={
                      to_string(category.id) == to_string(@on_behalf_form[:category_id].value)
                    }
                  >
                    {category.name}
                  </option>
                </select>
              </label>
              <.input
                field={@on_behalf_form[:expense_date]}
                type="date"
                label="Tanggal pengeluaran"
                required
              />
              <.input
                field={@on_behalf_form[:amount]}
                type="number"
                label="Nominal (Rp)"
                min="1"
                required
              />
            </div>
            <.input field={@on_behalf_form[:purpose]} type="text" label="Keperluan" required />
            <label class="form-control">
              <span class="label-text">Bukti struk (wajib)</span>
              <.live_file_input
                upload={@uploads.on_behalf_receipt}
                class="file-input min-h-11 w-full"
              />
            </label>
            <.button id="submit-on-behalf" class="min-h-11">Kirim Klaim Atas Nama</.button>
          </.form>
        </section>

        <section id="category-config" class="card bg-base-200 p-4 space-y-3">
          <h2 class="font-semibold">Kategori Reimbursement</h2>
          <p class="text-sm opacity-70">
            Batas kosong = tanpa batas (belum dikonfigurasi perusahaan).
            Kena pajak default tidak untuk penggantian berbukti riil.
          </p>
          <ul class="space-y-2">
            <li
              :for={category <- @categories}
              id={"category-#{category.id}"}
              class="flex flex-wrap items-center gap-2 rounded-box bg-base-100 p-3"
            >
              <span class="font-medium">{category.name}</span>
              <span class="badge badge-outline whitespace-nowrap">
                {if category.active, do: "Aktif", else: "Nonaktif"}
              </span>
              <span class="badge badge-outline whitespace-nowrap">
                Per klaim: {if category.max_per_claim,
                  do: Hris.Payroll.format_rupiah(category.max_per_claim),
                  else: "tanpa batas"}
              </span>
              <span class="badge badge-outline whitespace-nowrap">
                Per bulan: {if category.max_per_month,
                  do: Hris.Payroll.format_rupiah(category.max_per_month),
                  else: "tanpa batas"}
              </span>
              <span :if={category.taxable} class="badge badge-warning whitespace-nowrap">
                Kena pajak
              </span>
              <span class="badge badge-outline whitespace-nowrap">
                {if category.requires_supervisor, do: "Wajib atasan", else: "Langsung HR"}
              </span>
              <span class="ms-auto flex gap-2">
                <.button
                  id={"edit-category-#{category.id}"}
                  phx-click="edit_category"
                  phx-value-id={category.id}
                  class="btn-ghost min-h-11"
                >
                  Ubah
                </.button>
                <.button
                  id={"delete-category-#{category.id}"}
                  phx-click="delete_category"
                  phx-value-id={category.id}
                  class="btn-ghost min-h-11"
                >
                  Hapus
                </.button>
              </span>
            </li>
          </ul>

          <.form
            for={@category_form}
            id="category-form"
            phx-change="validate_category"
            phx-submit="save_category"
            class="space-y-3 border-t border-base-300 pt-3"
          >
            <h3 class="font-medium">
              {if @editing_category_id, do: "Ubah kategori", else: "Kategori baru"}
            </h3>
            <div class="grid gap-3 sm:grid-cols-3">
              <.input field={@category_form[:name]} type="text" label="Nama kategori" required />
              <.input
                field={@category_form[:max_per_claim]}
                type="number"
                label="Batas per klaim (kosong = tanpa batas)"
                min="1"
              />
              <.input
                field={@category_form[:max_per_month]}
                type="number"
                label="Batas per bulan (kosong = tanpa batas)"
                min="1"
              />
              <label class="form-control">
                <span class="label-text">Aktif</span>
                <select name="category[active]" class="select select-bordered min-h-11">
                  <option value="true" selected={@category_form[:active].value in [true, "true"]}>
                    Aktif
                  </option>
                  <option value="false" selected={@category_form[:active].value in [false, "false"]}>
                    Nonaktif
                  </option>
                </select>
              </label>
              <label class="form-control">
                <span class="label-text">Kena pajak</span>
                <select name="category[taxable]" class="select select-bordered min-h-11">
                  <option value="false" selected={@category_form[:taxable].value in [false, "false"]}>
                    Tidak kena pajak
                  </option>
                  <option value="true" selected={@category_form[:taxable].value in [true, "true"]}>
                    Kena pajak
                  </option>
                </select>
              </label>
              <label class="form-control">
                <span class="label-text">Persetujuan atasan</span>
                <select name="category[requires_supervisor]" class="select select-bordered min-h-11">
                  <option
                    value="true"
                    selected={@category_form[:requires_supervisor].value in [true, "true"]}
                  >
                    Wajib atasan
                  </option>
                  <option
                    value="false"
                    selected={@category_form[:requires_supervisor].value in [false, "false"]}
                  >
                    Langsung HR
                  </option>
                </select>
              </label>
            </div>
            <div class="flex flex-wrap gap-2">
              <.button id="save-category" class="min-h-11">Simpan Kategori</.button>
              <button
                :if={@editing_category_id}
                type="button"
                id="cancel-edit-category"
                phx-click="cancel_edit_category"
                class="btn btn-ghost min-h-11"
              >
                Batal Ubah
              </button>
            </div>
          </.form>
        </section>

        <section id="all-claims" class="space-y-3">
          <div class="flex flex-wrap items-end justify-between gap-3">
            <h2 class="font-semibold">Semua Klaim ({length(@claims)})</h2>
            <.form for={%{}} id="claim-status-filter" phx-change="filter_status">
              <label class="form-control">
                <span class="label-text">Filter status</span>
                <select name="status" class="select select-bordered min-h-11">
                  <option value="" selected={@status_filter == ""}>Semua status</option>
                  <option
                    :for={status <- Claim.statuses()}
                    value={status}
                    selected={@status_filter == status}
                  >
                    {Claim.status_label(status)}
                  </option>
                </select>
              </label>
            </.form>
          </div>
          <p :if={@claims == []} id="all-claims-empty" class="text-sm">Tidak ada klaim.</p>
          <.claim_card
            :for={claim <- @claims}
            claim={claim}
            id_prefix="all-claim"
            show_employee={true}
            show_history={true}
          />
        </section>
      </div>
    </Layouts.app>
    """
  end
end
