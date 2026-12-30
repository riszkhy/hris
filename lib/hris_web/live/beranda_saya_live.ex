defmodule HrisWeb.BerandaSayaLive do
  @moduledoc """
  Beranda Saya (FR-08, Sprint 6): ringkasan karyawan yang login —
  shift hari ini, status check-in + aksi cepat ke Absensi Saya,
  saldo cuti, dan pengajuan lembur/cuti sendiri yang masih menunggu.
  Hanya data karyawan bersangkutan (lewat `employees.user_id`);
  akun belum terhubung melihat pesan jelas, bukan data orang lain.
  """
  use HrisWeb, :live_view

  alias Hris.Attendance
  alias Hris.Leave
  alias Hris.Overtime
  alias Hris.Scheduling
  alias Hris.Scheduling.Shift

  @pending_statuses ~w(menunggu_atasan menunggu_hr)

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    employee = Scheduling.employee_for_user(user.id)

    socket =
      socket
      |> assign(:page_title, "Beranda Saya")
      |> assign(:employee, employee)
      |> assign(:today, Attendance.jakarta_today())

    socket =
      if employee do
        balance =
          case Leave.balance_summary(employee) do
            {:ok, summary} -> summary
            {:error, _reason} -> nil
          end

        socket
        |> assign(:today_status, Attendance.today_status(employee))
        |> assign(:next_assignment, Scheduling.next_assignment_for_employee(employee.id))
        |> assign(:balance, balance)
        |> assign(
          :pending_overtime,
          Enum.filter(Overtime.list_for_employee(employee.id), &(&1.status in @pending_statuses))
        )
        |> assign(
          :pending_leave,
          Enum.filter(Leave.list_for_employee(employee.id), &(&1.status in @pending_statuses))
        )
        |> assign(
          :active_loans,
          Enum.filter(
            Hris.Loans.list_for_employee(employee.id),
            &(&1.status in (Hris.Loans.Loan.waiting_statuses() ++
                              Hris.Loans.Loan.active_statuses()))
          )
        )
        |> assign(
          :pending_claims,
          Enum.filter(
            Hris.Reimbursements.list_for_employee(employee.id),
            &(&1.status in (@pending_statuses ++ ["disetujui"]))
          )
        )
      else
        socket
        |> assign(:today_status, nil)
        |> assign(:next_assignment, nil)
        |> assign(:balance, nil)
        |> assign(:pending_overtime, [])
        |> assign(:pending_leave, [])
        |> assign(:pending_claims, [])
        |> assign(:active_loans, [])
      end

    {:ok, socket}
  end

  defp check_in_label(:belum_check_in), do: "Belum Check-in"
  defp check_in_label(:sudah_check_in), do: "Sudah Check-in"
  defp check_in_label(:sudah_check_out), do: "Sudah Check-out"
  defp check_in_label(:tanpa_shift), do: "Belum ada shift hari ini"
  defp check_in_label(:jam_shift_tbd), do: "Jam shift belum diputuskan (TBD)"
  defp check_in_label(_other), do: "-"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path="/beranda-saya">
      <.header>
        Beranda Saya
        <:subtitle>FR-08 — ringkasan hari ini, hanya data Anda.</:subtitle>
      </.header>

      <div :if={is_nil(@employee)} id="no-employee-record" class="alert alert-warning">
        <p>
          Akun Anda belum terhubung ke data karyawan, jadi ringkasan belum bisa
          ditampilkan. Hubungi HR untuk menghubungkan akun ini ke data karyawan Anda.
        </p>
      </div>

      <div :if={@employee} class="space-y-4">
        <p id="employee-name" class="text-lg font-semibold">
          Halo, {@employee.name} ({@employee.employee_code})
        </p>

        <section id="today-card" class="card bg-base-200 p-4 space-y-2">
          <h2 class="font-semibold">Hari ini — {Calendar.strftime(@today, "%d/%m/%Y")}</h2>
          <p :if={@today_status.shift} id="today-shift">
            Shift: {@today_status.shift.name} ({Shift.hours_label(@today_status.shift)}),
            istirahat {@today_status.shift.break_minutes} menit
          </p>
          <p :if={is_nil(@today_status.shift)} id="today-no-shift">
            Belum ada shift aktif hari ini.
            <span :if={@next_assignment}>
              Shift berikutnya: {@next_assignment.shift.name} mulai {Calendar.strftime(
                @next_assignment.effective_from,
                "%d/%m/%Y"
              )}.
            </span>
          </p>
          <p id="today-check-in-status">
            Status absensi: <span class="font-semibold">{check_in_label(@today_status.state)}</span>
            <span :if={@today_status.attendance}>
              (check-in {Attendance.format_jakarta_time(@today_status.attendance.check_in_at)} WIB)
            </span>
          </p>
          <.link
            navigate={~p"/absensi-saya"}
            id="quick-check-in"
            class="btn btn-primary min-h-11 w-full sm:w-auto"
          >
            <%= if @today_status.state == :sudah_check_in do %>
              Check-out Sekarang
            <% else %>
              Check-in Sekarang
            <% end %>
          </.link>
        </section>

        <section id="leave-balance-card" class="card bg-base-200 p-4 space-y-1">
          <h2 class="font-semibold">Saldo cuti tahunan</h2>
          <%= if @balance do %>
            <p id="leave-balance-total">
              Sisa <span class="font-semibold">{@balance.total_remaining} hari</span>
              (tahun berjalan {@balance.entitlement_remaining} hari,
              bawaan {@balance.carryover_remaining} hari)
            </p>
          <% else %>
            <p id="leave-balance-tbd">
              Hak cuti karyawan harian masih belum diputuskan (TBD, OI-09).
            </p>
          <% end %>
          <.link navigate={~p"/cuti-saya"} class="link link-primary">Lihat Cuti Saya</.link>
        </section>

        <section id="pending-requests-card" class="card bg-base-200 p-4 space-y-2">
          <h2 class="font-semibold">Pengajuan menunggu</h2>
          <p :if={@pending_overtime == [] and @pending_leave == []} id="no-pending-requests">
            Tidak ada pengajuan lembur/cuti yang menunggu persetujuan.
          </p>
          <ul class="space-y-1">
            <li :for={request <- @pending_overtime} id={"pending-overtime-#{request.id}"}>
              Lembur {Attendance.format_jakarta_datetime(request.planned_start_at)} WIB — {Hris.Overtime.Request.status_label(
                request.status
              )}
            </li>
            <li :for={request <- @pending_leave} id={"pending-leave-#{request.id}"}>
              Cuti {Calendar.strftime(request.start_date, "%d/%m/%Y")} – {Calendar.strftime(
                request.end_date,
                "%d/%m/%Y"
              )} — {Hris.Leave.Request.status_label(request.status)}
            </li>
          </ul>
        </section>

        <section id="pending-loans-card" class="card bg-base-200 p-4 space-y-2">
          <h2 class="font-semibold">Kasbon saya</h2>
          <p :if={@active_loans == []} id="no-active-loans">
            Tidak ada kasbon menunggu atau aktif.
          </p>
          <ul class="space-y-1">
            <li :for={loan <- @active_loans} id={"active-loan-#{loan.id}"}>
              Kasbon — {Hris.Loans.Loan.status_label(loan.status)}
              <span :if={loan.status in Hris.Loans.Loan.active_statuses()}>
                · sisa {Hris.Payroll.format_rupiah(loan.outstanding_amount)}
              </span>
            </li>
          </ul>
          <.link navigate={~p"/klaim-saya"} id="beranda-loans-link" class="link link-primary">
            Buka Klaim & Kasbon Saya
          </.link>
        </section>

        <section id="pending-claims-card" class="card bg-base-200 p-4 space-y-2">
          <h2 class="font-semibold">Klaim reimbursement</h2>
          <p :if={@pending_claims == []} id="no-pending-claims">
            Tidak ada klaim yang menunggu persetujuan atau belum cair.
          </p>
          <ul class="space-y-1">
            <li :for={claim <- @pending_claims} id={"pending-claim-#{claim.id}"}>
              {claim.category_name} — {Hris.Reimbursements.Claim.status_label(claim.status)}
            </li>
          </ul>
          <.link navigate={~p"/klaim-saya"} id="beranda-claims-link" class="link link-primary">
            Buka Klaim & Kasbon Saya
          </.link>
        </section>

        <section id="pwa-install-card" class="card bg-base-200 p-4 space-y-2">
          <h2 class="font-semibold">Pasang aplikasi di HP</h2>
          <p>
            HRIS bisa dipasang seperti aplikasi (PWA). Di Android, ketuk tombol
            pasang bila muncul. Di iPhone (Safari): ketuk Bagikan, lalu
            "Tambah ke Layar Utama".
          </p>
          <button type="button" id="pwa-install-btn" class="btn btn-secondary min-h-11" hidden>
            Pasang HRIS
          </button>
          <p class="text-sm opacity-70">
            Catatan: check-in tetap butuh koneksi internet. Mode antrean offline
            belum tersedia (menunggu jawaban cek sinyal pabrik, OI-12).
          </p>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
