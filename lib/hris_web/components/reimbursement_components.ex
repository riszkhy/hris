defmodule HrisWeb.ReimbursementComponents do
  @moduledoc """
  Komponen tampilan klaim reimbursement (FR-24 Sprint 24)
  dipakai Klaim Saya, Klaim Bawahan, dan panel HR: kartu klaim
  mobile + badge nowrap + riwayat. Murni tampilan — otorisasi
  tetap di `Hris.Reimbursements` + controller bukti.
  """
  use HrisWeb, :html

  alias Hris.Payroll
  alias Hris.Reimbursements.Claim
  alias Hris.Reimbursements.ClaimHistory

  @doc "Banner pagar storage produksi belum S3: klaim tidak bisa diajukan tanpa bukti."
  def storage_banner(assigns) do
    ~H"""
    <div
      :if={Hris.Reimbursements.storage_blocked?()}
      id="reimbursement-storage-warning"
      class="alert alert-warning"
      role="alert"
    >
      <p>
        Penyimpanan bukti belum terkonfigurasi ke object storage (IS3) di
        produksi, jadi pengajuan klaim diblokir — bukti struk wajib dan tidak
        boleh hilang saat deploy. Hubungi admin untuk memasang secret <code>R2_*</code>.
      </p>
    </div>
    """
  end

  attr :claim, :map, required: true
  attr :duplicate_count, :integer, default: 0
  attr :show_employee, :boolean, default: false
  attr :show_history, :boolean, default: false
  attr :id_prefix, :string, default: "claim"
  slot :actions

  @doc "Kartu satu klaim: kategori, tanggal, nominal, status, bukti, riwayat opsional."
  def claim_card(assigns) do
    ~H"""
    <article id={"#{@id_prefix}-#{@claim.id}"} class="card bg-base-200 p-4 space-y-2">
      <div class="flex flex-wrap items-start justify-between gap-2">
        <div>
          <p :if={@show_employee} class="font-semibold">
            {@claim.employee.name} ({@claim.employee.employee_code})
          </p>
          <p class="font-semibold">{@claim.category_name}</p>
          <p class="text-sm opacity-70">
            Pengeluaran {fmt_date(@claim.expense_date)} · diajukan {fmt_datetime(@claim.inserted_at)} WIB
          </p>
        </div>
        <span class={["badge whitespace-nowrap", status_badge(@claim.status)]}>
          {Claim.status_label(@claim.status)}
        </span>
      </div>

      <p class="flex flex-wrap gap-1 text-sm">
        <span :if={@claim.supervisor_missing} class="badge badge-warning whitespace-nowrap">
          Tanpa atasan
        </span>
        <span :if={@claim.input_by_hr} class="badge badge-outline whitespace-nowrap">
          Diinput HR atas nama
        </span>
        <span :if={@claim.taxable} class="badge badge-outline whitespace-nowrap">
          Kena pajak
        </span>
        <span :if={@duplicate_count > 0} class="badge badge-warning whitespace-nowrap">
          Peringatan dobel: {@duplicate_count} klaim serupa 30 hari
        </span>
      </p>

      <dl class="grid grid-cols-2 gap-2 text-sm">
        <div>
          <dt class="opacity-70">Nominal diajukan</dt>
          <dd class="font-semibold tabular-nums">{rp(@claim.amount)}</dd>
        </div>
        <div :if={@claim.approved_amount}>
          <dt class="opacity-70">Nominal disetujui</dt>
          <dd class="font-semibold tabular-nums">{rp(@claim.approved_amount)}</dd>
        </div>
        <div :if={@claim.payout_method}>
          <dt class="opacity-70">Jalur cair</dt>
          <dd>{Claim.payout_method_label(@claim.payout_method)}</dd>
        </div>
        <div :if={@claim.paid_on}>
          <dt class="opacity-70">Tanggal cair</dt>
          <dd>{fmt_date(@claim.paid_on)}</dd>
        </div>
      </dl>

      <p class="text-sm"><span class="opacity-70">Keperluan:</span> {@claim.purpose}</p>
      <p :if={@claim.partial_reason} class="text-sm">
        <span class="opacity-70">Alasan setujui sebagian:</span> {@claim.partial_reason}
      </p>
      <p :if={@claim.rejection_reason} class="text-sm">
        <span class="opacity-70">Alasan penolakan:</span> {@claim.rejection_reason}
      </p>
      <p :if={@claim.payout_note} class="text-sm">
        <span class="opacity-70">Metode cair:</span> {@claim.payout_note}
      </p>
      <p
        :if={
          @claim.status == "disetujui" && @claim.payout_method == "payroll" &&
            match?(%Hris.Payroll.Adjustment{}, @claim.payroll_adjustment)
        }
        class="text-sm"
      >
        Sudah masuk run payroll gajian {fmt_date(@claim.payroll_adjustment.payroll_run.payday_date)} —
        cair saat run terbit.
      </p>

      <p class="flex flex-wrap gap-2 text-sm">
        <a
          href={~p"/klaim/#{@claim.id}/bukti"}
          id={"#{@id_prefix}-receipt-#{@claim.id}"}
          class="btn btn-outline btn-sm min-h-11"
          target="_blank"
          rel="noopener"
        >
          Lihat Bukti Struk
        </a>
        <a
          :if={@claim.proof_storage_key}
          href={~p"/klaim/#{@claim.id}/bukti-transfer"}
          id={"#{@id_prefix}-proof-#{@claim.id}"}
          class="btn btn-outline btn-sm min-h-11"
          target="_blank"
          rel="noopener"
        >
          Lihat Bukti Transfer
        </a>
      </p>

      <div :if={@actions != []} class="space-y-3 border-t border-base-300 pt-3">
        {render_slot(@actions)}
      </div>

      <details :if={@show_history} id={"#{@id_prefix}-history-#{@claim.id}"}>
        <summary class="min-h-11 cursor-pointer py-2 text-sm font-medium">Riwayat klaim</summary>
        <ul class="space-y-1 text-sm">
          <li :for={entry <- history_entries(@claim)}>
            {fmt_datetime(entry.inserted_at)} WIB — {ClaimHistory.event_label(entry.event)}
            <span :if={entry.actor}>oleh {entry.actor.email}</span>
            <span :if={entry.reason}>· {entry.reason}</span>
          </li>
        </ul>
      </details>
    </article>
    """
  end

  defp history_entries(%Claim{history: history}) when is_list(history) do
    Enum.sort_by(history, &{&1.inserted_at, &1.id})
  end

  defp history_entries(_claim), do: []

  defp status_badge("menunggu_atasan"), do: "badge-warning"
  defp status_badge("menunggu_hr"), do: "badge-warning"
  defp status_badge("disetujui"), do: "badge-info"
  defp status_badge("cair"), do: "badge-success"
  defp status_badge("ditolak"), do: "badge-error"
  defp status_badge(_other), do: "badge-outline"

  defp rp(amount), do: Payroll.format_rupiah(amount)
  defp fmt_date(%Date{} = date), do: Calendar.strftime(date, "%d/%m/%Y")
  defp fmt_date(_other), do: "-"

  defp fmt_datetime(%DateTime{} = datetime) do
    datetime
    |> Hris.Attendance.to_jakarta()
    |> Calendar.strftime("%d/%m/%Y %H.%M")
  end

  defp fmt_datetime(_other), do: "-"

  @doc "Pesan error konteks reimbursement untuk LiveView."
  def error_message(:unauthorized),
    do: "Anda tidak memiliki izin reimbursement.manage."

  def error_message(:not_own_claim), do: "Klaim ini bukan milik Anda."
  def error_message(:not_supervisor), do: "Klaim ini bukan bawahan langsung Anda."
  def error_message(:cannot_approve_own), do: "Tidak bisa menyetujui/mencairkan klaim sendiri."
  def error_message(:invalid_status), do: "Klaim ini sudah diproses atau statusnya berubah."
  def error_message(:category_not_found), do: "Kategori tidak ditemukan."

  def error_message(:category_inactive),
    do: "Kategori nonaktif tidak bisa dipilih untuk klaim baru."

  def error_message(:category_in_use),
    do: "Kategori sudah dipakai klaim; nonaktifkan saja, jangan dihapus."

  def error_message(:expense_date_invalid), do: "Tanggal pengeluaran tidak valid."
  def error_message(:expense_date_future), do: "Tanggal pengeluaran tidak boleh masa depan."

  def error_message(:expense_date_too_old),
    do: "Tanggal pengeluaran terlalu lama: backdate maks 60 hari."

  def error_message(:amount_invalid), do: "Nominal harus angka rupiah lebih dari 0."
  def error_message(:purpose_required), do: "Keperluan wajib diisi (min. 3 karakter)."

  def error_message({:over_claim_cap, cap}),
    do: "Nominal melebihi batas per klaim kategori ini (#{rp(cap)})."

  def error_message({:over_monthly_cap, cap}),
    do: "Total klaim kategori ini bulan tersebut melebihi batas per bulan (#{rp(cap)})."

  def error_message(:duplicate_receipt),
    do: "Bukti struk yang sama persis sudah pernah diajukan; klaim dobel ditolak."

  def error_message(:storage_not_configured),
    do:
      "Penyimpanan bukti belum terkonfigurasi di produksi, pengajuan diblokir. " <>
        "Hubungi admin untuk memasang secret R2_*."

  def error_message(:document_file_required), do: "Bukti struk wajib dipilih."

  def error_message(:document_invalid_type),
    do: "Format bukti harus jpg, png, webp, atau PDF (ekstensi dan tipe harus cocok)."

  def error_message(:document_content_mismatch),
    do: "Isi berkas bukti tidak cocok dengan formatnya; berkas ditolak."

  def error_message(:document_too_large), do: "Berkas bukti maks 10 MB."
  def error_message(:rejection_reason_required), do: "Alasan penolakan wajib diisi."

  def error_message(:partial_reason_required),
    do: "Setujui sebagian wajib disertai alasan."

  def error_message(:approved_over_claimed),
    do: "Nominal disetujui tidak boleh melebihi nominal diajukan."

  def error_message(:payout_method_invalid), do: "Jalur cair tidak valid."

  def error_message(:payout_via_payroll),
    do: "Klaim ini jalur cairnya via payroll, bukan transfer manual."

  def error_message(:paid_on_invalid), do: "Tanggal cair tidak valid."
  def error_message(:paid_on_future), do: "Tanggal cair tidak boleh masa depan."
  def error_message(:payout_note_required), do: "Metode transfer wajib diisi."

  def error_message({:storage_failed, _reason}),
    do: "Berkas bukti gagal disimpan ke storage, coba lagi."

  def error_message(%Ecto.Changeset{} = changeset) do
    errors =
      changeset
      |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
        Enum.reduce(opts, message, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)
      end)
      |> Enum.map_join(", ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)

    "Data ditolak: #{errors}"
  end

  def error_message(_other), do: "Memproses klaim gagal, coba lagi."
end
