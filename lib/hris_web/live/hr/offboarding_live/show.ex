defmodule HrisWeb.Hr.OffboardingLive.Show do
  @moduledoc """
  Detail offboarding (FR-16 Sprint 18): `/hr/offboarding/:id`.
  Otorisasi satu fungsi `Offboarding.can_view_offboarding?/2` —
  pemegang view/manage, karyawan sendiri yang dikabari, atasan
  snapshot, atau penunjuk akun tugasnya; URL langsung tanpa hak
  ditolak server-side. Jenis keluar hanya tampil ke view/manage,
  rincian alasan + catatan sensitif hanya manage, tugas sensitif
  disaring dari atasan/karyawan di decorate. Peringatan
  keterkaitan, penanda payroll, snapshot cuti, dan tombol
  tindakan HR hanya untuk layar HR.
  """
  use HrisWeb, :live_view

  import HrisWeb.OffboardingComponents

  alias Hris.Offboarding
  alias Hris.Offboarding.{EmployeeOffboarding, History}
  alias HrisWeb.OffboardingLiveHelpers

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    user = socket.assigns.current_scope.user
    offboarding = Offboarding.get_offboarding(id)

    if offboarding && Offboarding.can_view_offboarding?(user, offboarding) do
      {:ok,
       socket
       |> assign(:page_title, "Offboarding #{offboarding.snapshot_name}")
       |> assign(:offboarding_id, offboarding.id)
       |> load_data()}
    else
      {:ok,
       socket
       |> put_flash(:error, "Offboarding tidak ditemukan atau Anda tidak berhak melihatnya.")
       |> redirect(to: ~p"/")}
    end
  end

  defp load_data(socket) do
    user = socket.assigns.current_scope.user
    offboarding = Offboarding.get_offboarding(socket.assigns.offboarding_id)
    access = Offboarding.access(user, offboarding)

    sensitive_task_ids =
      offboarding.tasks |> Enum.filter(& &1.sensitive) |> MapSet.new(& &1.id)

    history =
      if access.hr_view do
        offboarding.history
      else
        Enum.reject(offboarding.history, &MapSet.member?(sensitive_task_ids, &1.task_id))
      end

    socket
    |> assign(:offboarding, offboarding)
    |> assign(:access, access)
    |> assign(:history, history)
    |> assign(:entry, Offboarding.decorate(offboarding, Hris.Attendance.jakarta_today(), user))
    |> assign(:can_manage, Offboarding.can_manage?(user))
    |> assign(:user_options, Offboarding.assignable_user_options())
    |> assign(
      :warnings,
      if(access.hr_view,
        do: Offboarding.warnings(offboarding.employee_id, offboarding.effective_on),
        else: []
      )
    )
    |> assign(:payroll_marker, access.hr_view && Offboarding.payroll_marker(offboarding))
    # Penanda sisa kasbon (FR-25): nominal hanya layar HR yang
    # juga loans.manage; tanpa loans.manage penanda generik
    # tanpa nominal/alasan.
    |> assign(:can_loans, Hris.Loans.can_manage?(user))
    |> assign(
      :loan_marker,
      if(access.hr_view, do: Hris.Loans.offboarding_marker(offboarding.employee_id))
    )
    |> assign(:tenure, Offboarding.tenure(offboarding))
    |> assign(:cancel_form, to_form(%{"reason" => ""}, as: :cancel))
    |> assign(:complete_form, to_form(%{"reason" => ""}, as: :complete_manual))
    |> assign(
      :details_form,
      to_form(
        %{
          "exit_reason_detail" => offboarding.exit_reason_detail || "",
          "notify_employee" => to_string(offboarding.notify_employee)
        },
        as: :details
      )
    )
    |> assign(
      :exit_type_form,
      to_form(%{"exit_type" => offboarding.exit_type, "reason" => ""}, as: :exit_type_change)
    )
    |> assign(:record_leave_form, to_form(%{"reason" => ""}, as: :record_leave))
    |> assign(
      :deactivate_account_form,
      to_form(%{"reason" => ""}, as: :deactivate_account)
    )
    |> assign(
      :deactivate_employee_form,
      to_form(%{"reason" => ""}, as: :deactivate_employee)
    )
  end

  @impl true
  def handle_event(event, params, socket)
      when event in ["complete_task", "skip_task", "reopen_task", "assign_task"] do
    user = socket.assigns.current_scope.user

    case OffboardingLiveHelpers.task_event(event, params, user) do
      {:ok, message} -> {:noreply, socket |> put_flash(:info, message) |> load_data()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("loan_exit_settlement", %{"loan_id" => id} = params, socket) do
    user = socket.assigns.current_scope.user
    loan = Hris.Loans.get_loan(id)

    cond do
      is_nil(loan) ->
        {:noreply, put_flash(socket, :error, "Kasbon tidak ditemukan.")}

      true ->
        case Hris.Loans.record_exit_settlement(loan, user, params) do
          {:ok, _loan} ->
            {:noreply,
             socket
             |> put_flash(:info, "Penyelesaian sisa kasbon tercatat.")
             |> load_data()}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, HrisWeb.LoanComponents.error_message(reason))}
        end
    end
  end

  def handle_event("cancel", %{"cancel" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Offboarding.cancel_offboarding(user, socket.assigns.offboarding_id, params["reason"]) do
      {:ok, _offboarding} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Offboarding dibatalkan. Akun/karyawan yang sudah dinonaktifkan tidak diaktifkan kembali otomatis."
         )
         |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("complete_manual", %{"complete_manual" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Offboarding.complete_offboarding_manual(
           user,
           socket.assigns.offboarding_id,
           params["reason"]
         ) do
      {:ok, _offboarding} ->
        {:noreply, socket |> put_flash(:info, "Offboarding ditandai selesai.") |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("update_details", %{"details" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Offboarding.update_details(user, socket.assigns.offboarding_id, params) do
      {:ok, _offboarding} ->
        {:noreply, socket |> put_flash(:info, "Rincian proses keluar diperbarui.") |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("change_exit_type", %{"exit_type_change" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Offboarding.change_exit_type(
           user,
           socket.assigns.offboarding_id,
           params["exit_type"],
           params["reason"]
         ) do
      {:ok, _offboarding} ->
        {:noreply, socket |> put_flash(:info, "Jenis keluar diubah dan tercatat.") |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("deactivate_account", %{"deactivate_account" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Offboarding.deactivate_account(user, socket.assigns.offboarding_id, params["reason"]) do
      {:ok, _offboarding} ->
        {:noreply,
         socket
         |> put_flash(:info, "Akun dinonaktifkan dan sesi loginnya diputus.")
         |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("deactivate_employee", %{"deactivate_employee" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Offboarding.deactivate_employee(user, socket.assigns.offboarding_id, params["reason"]) do
      {:ok, _offboarding} ->
        {:noreply, socket |> put_flash(:info, "Data karyawan dinonaktifkan.") |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("close_shift", _params, socket) do
    user = socket.assigns.current_scope.user

    case Offboarding.close_shift_assignments(user, socket.assigns.offboarding_id) do
      {:ok, %{closed: closed, removed_future: removed}} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Penugasan shift ditutup: #{closed} ditutup pada hari terakhir, #{removed} masa depan dihapus."
         )
         |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("record_leave", %{"record_leave" => params}, socket) do
    user = socket.assigns.current_scope.user

    case Offboarding.record_leave_balance(user, socket.assigns.offboarding_id, params["reason"]) do
      {:ok, _offboarding} ->
        {:noreply, socket |> put_flash(:info, "Snapshot sisa cuti dicatat.") |> load_data()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  defp payroll_status_label(:published), do: "Slip terakhir sudah terbit"
  defp payroll_status_label(:published_without_payslip), do: "Run terbit tanpa slip karyawan ini"
  defp payroll_status_label(:draft), do: "Slip terakhir masih draf"
  defp payroll_status_label(:draft_without_payslip), do: "Run draf, slip belum dibuat"
  defp payroll_status_label(:no_run), do: "Run periode ini belum ada"
  defp payroll_status_label(_other), do: "-"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/hr/offboarding">
      <.header>
        Offboarding {@offboarding.snapshot_name}
        <:subtitle>
          {@offboarding.snapshot_department || "Tanpa departemen"} · {@offboarding.snapshot_position ||
            "Tanpa jabatan"} · atasan {@offboarding.snapshot_supervisor_name || "—"} · hari terakhir {Offboarding.format_date(
            @offboarding.effective_on
          )}
          <span :if={@access.hr_view}>
            · {EmployeeOffboarding.exit_type_label(@offboarding.exit_type)}
          </span>
          <span :if={@offboarding.notice_on}>
            · pemberitahuan {Offboarding.format_date(@offboarding.notice_on)}
          </span>
          <span :if={@tenure}>· masa kerja {@tenure.text}</span>
        </:subtitle>
        <:actions>
          <.offboarding_status_badge status={@offboarding.status} />
          <.link
            :if={@access.hr_view}
            navigate={~p"/hr/offboarding"}
            class="btn btn-ghost min-h-11"
          >
            Kembali
          </.link>
        </:actions>
      </.header>

      <section id="offboarding-progress" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <div class="flex flex-wrap items-center justify-between gap-2 pb-2">
          <h2 class="text-lg font-semibold tracking-tight">Progres</h2>
          <span :if={@can_manage} class="badge badge-ghost whitespace-nowrap">
            Karyawan {if @offboarding.notify_employee, do: "dikabari", else: "tidak dikabari"}
          </span>
        </div>
        <.progress_bar entry={@entry} />
        <p :if={@offboarding.completed_at} class="pt-3 text-sm leading-relaxed break-words">
          Selesai {Hris.Attendance.format_jakarta_datetime(@offboarding.completed_at)} WIB
          <span :if={@can_manage && @offboarding.completed_reason}>
            — {@offboarding.completed_reason}
          </span>
        </p>
        <p :if={@offboarding.cancelled_at} class="pt-3 text-sm leading-relaxed break-words">
          Dibatalkan {Hris.Attendance.format_jakarta_datetime(@offboarding.cancelled_at)} WIB
          <span :if={@can_manage && @offboarding.cancelled_reason}>
            — {@offboarding.cancelled_reason}
          </span>
        </p>
      </section>

      <.warnings_panel :if={@access.hr_view} warnings={@warnings} />

      <section
        :if={@access.hr_view && @loan_marker}
        id="offboarding-loan-marker"
        class="rounded-box border-2 border-error bg-error/10 p-4 sm:p-5 space-y-3"
      >
        <h2 class="text-lg font-semibold tracking-tight text-error">
          Sisa Kasbon Karyawan Keluar
        </h2>
        <p :if={@can_loans} class="text-sm" id="offboarding-loan-total">
          {@loan_marker.count} kasbon aktif/menunggak dengan total sisa <strong class="tabular-nums">
            {Hris.Payroll.format_rupiah(@loan_marker.total_outstanding)}
          </strong>. Sistem tidak otomatis memotong pesangon/kompensasi;
          pilihan penyelesaian dicatat HR di bawah.
        </p>
        <p :if={not @can_loans} class="text-sm" id="offboarding-loan-generic">
          Karyawan ini masih punya sisa kasbon. Nominal/alasan hanya
          loans.manage; hubungi HR/Finance pemegang izin kasbon.
        </p>
        <div :if={@can_loans} class="space-y-3">
          <article
            :for={loan <- @loan_marker.loans}
            id={"offboarding-loan-#{loan.id}"}
            class="rounded-box bg-base-100 p-3 space-y-2"
          >
            <p class="text-sm">
              Kasbon {Hris.Payroll.format_rupiah(Hris.Loans.Loan.final_amount(loan))} ·
              sisa
              <strong class="tabular-nums">
                {Hris.Payroll.format_rupiah(loan.outstanding_amount)}
              </strong>
              · {Hris.Loans.Loan.status_label(loan.status)}
              <span :if={loan.exit_settlement_choice}>
                · penyelesaian: {Hris.Loans.Loan.exit_choice_label(loan.exit_settlement_choice)}
              </span>
            </p>
            <.form
              for={%{}}
              id={"offboarding-loan-settlement-#{loan.id}"}
              phx-submit="loan_exit_settlement"
              class="grid gap-2 sm:grid-cols-2"
            >
              <input type="hidden" name="loan_id" value={loan.id} />
              <label class="form-control">
                <span class="label-text">Pilihan penyelesaian</span>
                <select name="exit_settlement_choice" class="select select-bordered min-h-11" required>
                  <option value="">Pilih penyelesaian</option>
                  <option
                    :for={choice <- Hris.Loans.Loan.exit_choices()}
                    value={choice}
                    selected={choice == loan.exit_settlement_choice}
                  >
                    {Hris.Loans.Loan.exit_choice_label(choice)}
                  </option>
                </select>
              </label>
              <label class="form-control">
                <span class="label-text">Catatan keputusan (wajib)</span>
                <input
                  type="text"
                  name="exit_settlement_note"
                  value={loan.exit_settlement_note}
                  class="input input-bordered min-h-11"
                  required
                />
              </label>
              <.button
                id={"offboarding-loan-settlement-submit-#{loan.id}"}
                class="min-h-11 sm:col-span-2"
              >
                Catat Penyelesaian Kasbon
              </.button>
            </.form>
          </article>
          <.link navigate={~p"/hr/kasbon"} id="offboarding-loan-link" class="link link-primary">
            Buka panel kasbon
          </.link>
        </div>
      </section>

      <section
        :if={@access.hr_view}
        id="offboarding-payroll-leave"
        class="grid gap-4 rounded-box bg-base-200/60 p-4 sm:p-5 lg:grid-cols-2"
      >
        <div>
          <h2 class="pb-2 text-lg font-semibold tracking-tight">Penanda Slip Terakhir</h2>
          <p class="text-sm leading-relaxed break-words">
            Periode cut-off {Offboarding.format_date(@payroll_marker.period_start)} s.d. {Offboarding.format_date(
              @payroll_marker.period_end
            )}, gajian {Offboarding.format_date(@payroll_marker.payday_date)}.
          </p>
          <p class="pt-1 text-sm font-medium">{payroll_status_label(@payroll_marker.status)}</p>
          <p class="pt-1 text-sm leading-relaxed text-base-content/70">
            Urutan aman: slip terbit → salinan diserahkan → akun nonaktif →
            karyawan nonaktif. Pesangon/kompensasi/sisa cuti tidak dihitung
            sistem (TBD/HR).
          </p>
        </div>
        <div>
          <h2 class="pb-2 text-lg font-semibold tracking-tight">Snapshot Sisa Cuti</h2>
          <%= cond do %>
            <% is_nil(@offboarding.leave_snapshot_at) -> %>
              <p class="text-sm leading-relaxed text-base-content/70">
                Belum dicatat. Catat dari tombol tindakan HR di bawah.
              </p>
            <% @offboarding.leave_daily_tbd -> %>
              <p class="text-sm leading-relaxed">
                Saldo cuti Harian masih <span class="font-medium">TBD</span>
                (belum diputuskan) — dicatat {Hris.Attendance.format_jakarta_datetime(
                  @offboarding.leave_snapshot_at
                )} WIB
                tanpa angka karangan.
              </p>
            <% true -> %>
              <dl class="grid grid-cols-2 gap-x-4 gap-y-1 text-sm">
                <dt class="text-base-content/70">Tahun</dt>
                <dd class="tabular-nums">{@offboarding.leave_snapshot_year}</dd>
                <dt class="text-base-content/70">Jatah</dt>
                <dd class="tabular-nums">{@offboarding.leave_entitlement_days} hari</dd>
                <dt class="text-base-content/70">Carryover</dt>
                <dd class="tabular-nums">
                  {@offboarding.leave_carryover_days} hari
                  <span :if={@offboarding.leave_carryover_expires_on}>
                    (hangus {Offboarding.format_date(@offboarding.leave_carryover_expires_on)})
                  </span>
                </dd>
                <dt class="text-base-content/70">Terpakai</dt>
                <dd class="tabular-nums">{@offboarding.leave_used_days} hari</dd>
                <dt class="text-base-content/70">Sisa</dt>
                <dd class="font-medium tabular-nums">{@offboarding.leave_remaining_days} hari</dd>
              </dl>
              <p class="pt-1 text-xs text-base-content/60">
                Dicatat {Hris.Attendance.format_jakarta_datetime(@offboarding.leave_snapshot_at)} WIB<span :if={
                  @offboarding.leave_snapshot_by
                }> oleh {@offboarding.leave_snapshot_by.email}</span>. Snapshot tidak berubah walau saldo berubah.
              </p>
          <% end %>
        </div>
      </section>

      <section
        :if={@can_manage && @offboarding.status == "berjalan"}
        id="offboarding-hr-actions"
        class="rounded-box bg-base-200/60 p-4 sm:p-5"
      >
        <h2 class="pb-1 text-lg font-semibold tracking-tight">Tindakan HR</h2>
        <p class="pb-3 text-sm leading-relaxed text-base-content/70">
          Penonaktifan akun/karyawan sesudah hari terakhir tanpa alasan;
          pada/sebelum hari terakhir wajib alasan. Akun dinonaktifkan lewat
          jalur Setting (sesi terputus, guard System Admin terakhir berlaku).
        </p>
        <div class="grid gap-4 md:grid-cols-2">
          <.form for={@record_leave_form} id="offboarding-record-leave-form" phx-submit="record_leave">
            <h3 class="pb-1 font-semibold">Catat Sisa Cuti</h3>
            <.input
              field={@record_leave_form[:reason]}
              type="text"
              label="Alasan pencatatan ulang (wajib bila sudah pernah dicatat)"
            />
            <button type="submit" class="btn btn-outline mt-2 min-h-11 w-full sm:w-auto">
              Catat Snapshot Cuti
            </button>
          </.form>
          <div>
            <h3 class="pb-1 font-semibold">Tutup Penugasan Shift</h3>
            <p class="pb-2 text-sm leading-relaxed text-base-content/70">
              Penugasan terbuka ditutup pada hari terakhir; jadwal masa depan dihapus.
            </p>
            <button
              type="button"
              id="offboarding-close-shift"
              phx-click="close_shift"
              class="btn btn-outline min-h-11 w-full sm:w-auto"
            >
              Tutup Shift pada Hari Terakhir
            </button>
          </div>
          <.form
            for={@deactivate_account_form}
            id="offboarding-deactivate-account-form"
            phx-submit="deactivate_account"
          >
            <h3 class="pb-1 font-semibold">Nonaktifkan Akun</h3>
            <.input
              field={@deactivate_account_form[:reason]}
              type="text"
              label="Alasan (wajib bila lebih awal)"
            />
            <button
              type="submit"
              class="btn btn-error btn-outline mt-2 min-h-11 w-full sm:w-auto"
              data-confirm="Nonaktifkan akun karyawan ini? Sesi loginnya langsung terputus."
            >
              Nonaktifkan Akun
            </button>
          </.form>
          <.form
            for={@deactivate_employee_form}
            id="offboarding-deactivate-employee-form"
            phx-submit="deactivate_employee"
          >
            <h3 class="pb-1 font-semibold">Nonaktifkan Karyawan</h3>
            <.input
              field={@deactivate_employee_form[:reason]}
              type="text"
              label="Alasan (wajib bila lebih awal)"
            />
            <button
              type="submit"
              class="btn btn-error btn-outline mt-2 min-h-11 w-full sm:w-auto"
              data-confirm="Nonaktifkan data karyawan ini?"
            >
              Nonaktifkan Karyawan
            </button>
          </.form>
        </div>
      </section>

      <section
        :if={@can_manage && @offboarding.status == "berjalan"}
        id="offboarding-sensitive-details"
        class="grid gap-6 rounded-box bg-base-200/60 p-4 sm:p-5 lg:grid-cols-2"
      >
        <.form for={@details_form} id="offboarding-details-form" phx-submit="update_details">
          <h3 class="pb-1 font-semibold">Rincian Alasan & Kabar Karyawan</h3>
          <p class="pb-2 text-sm leading-relaxed text-base-content/70">
            Rincian hanya terlihat HR manage; tidak masuk notifikasi, email, panel, atau laporan.
          </p>
          <.input
            field={@details_form[:exit_reason_detail]}
            type="textarea"
            label="Rincian alasan (khusus HR manage)"
            rows="3"
          />
          <.input
            field={@details_form[:notify_employee]}
            type="checkbox"
            label="Kabari karyawan (tidak berlaku untuk meninggal)"
          />
          <button type="submit" class="btn btn-primary mt-2 min-h-11 w-full sm:w-auto">
            Simpan Rincian
          </button>
        </.form>
        <.form
          for={@exit_type_form}
          id="offboarding-exit-type-form"
          phx-submit="change_exit_type"
        >
          <h3 class="pb-1 font-semibold">Ubah Jenis Keluar</h3>
          <p class="pb-2 text-sm leading-relaxed text-base-content/70">
            Hanya HR manage beralasan dan tercatat riwayat; tugas snapshot tidak disaring ulang.
          </p>
          <.input
            field={@exit_type_form[:exit_type]}
            type="select"
            label="Jenis keluar"
            options={
              for type <- EmployeeOffboarding.exit_types(),
                  do: {EmployeeOffboarding.exit_type_label(type), type}
            }
          />
          <.input field={@exit_type_form[:reason]} type="text" label="Alasan (wajib)" required />
          <button
            type="submit"
            class="btn btn-outline mt-2 min-h-11 w-full sm:w-auto"
            data-confirm="Ubah jenis keluar offboarding ini?"
          >
            Ubah Jenis
          </button>
        </.form>
      </section>

      <section class="space-y-3">
        <div class="flex flex-wrap items-center justify-between gap-2">
          <h2 class="text-lg font-semibold tracking-tight">Checklist Tugas</h2>
          <span class="badge badge-ghost whitespace-nowrap tabular-nums">
            {@entry.done}/{@entry.total} tuntas
          </span>
        </div>
        <.task_card
          :for={task_entry <- @entry.tasks}
          offboarding={@offboarding}
          task_entry={task_entry}
          actor={@current_scope.user}
          can_manage={@can_manage}
          user_options={@user_options}
        />
      </section>

      <section
        :if={@can_manage && @offboarding.status == "berjalan"}
        id="offboarding-manage-actions"
        class="grid gap-6 rounded-box bg-base-200/60 p-4 sm:p-5 lg:grid-cols-2"
      >
        <.form for={@complete_form} id="offboarding-complete-form" phx-submit="complete_manual">
          <h3 class="pb-1 font-semibold">Tandai Selesai Manual</h3>
          <p class="pb-2 text-sm leading-relaxed text-base-content/70">
            Tutup offboarding tanpa menunggu semua tugas tuntas.
          </p>
          <.input field={@complete_form[:reason]} type="text" label="Alasan (wajib)" required />
          <button type="submit" class="btn btn-success mt-2 min-h-11 w-full sm:w-auto">
            Selesai Manual
          </button>
        </.form>
        <.form for={@cancel_form} id="offboarding-cancel-form" phx-submit="cancel">
          <h3 class="pb-1 font-semibold">Batalkan Offboarding</h3>
          <p class="pb-2 text-sm leading-relaxed text-base-content/70">
            Hentikan checklist ini; riwayat tetap tersimpan dan akun/karyawan
            yang sudah dinonaktifkan tidak hidup kembali otomatis.
          </p>
          <.input field={@cancel_form[:reason]} type="text" label="Alasan (wajib)" required />
          <button
            type="submit"
            class="btn btn-error btn-outline mt-2 min-h-11 w-full sm:w-auto"
            data-confirm="Batalkan offboarding ini?"
          >
            Batalkan
          </button>
        </.form>
      </section>

      <section id="offboarding-history" class="rounded-box bg-base-200/60 p-4 sm:p-5">
        <h2 class="pb-2 text-lg font-semibold tracking-tight">Riwayat</h2>
        <ul class="divide-y divide-base-300/60 text-sm">
          <li
            :for={history <- @history}
            id={"offboarding-history-#{history.id}"}
            class="py-2 leading-relaxed break-words first:pt-0 last:pb-0"
          >
            <span class="font-medium">{History.action_label(history.action)}</span>
            <span :if={history.detail}>· {history.detail}</span>
            <span class="text-base-content/60">
              · {Hris.Attendance.format_jakarta_datetime(history.inserted_at)} WIB
              <span :if={history.actor}>· {history.actor.email}</span>
            </span>
            <span :if={@can_manage && history.reason} class="block text-base-content/70">
              Alasan: {history.reason}
            </span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
