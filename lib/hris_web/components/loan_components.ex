defmodule HrisWeb.LoanComponents do
  @moduledoc """
  Komponen tampilan kasbon (FR-25 Sprint 24) dipakai Klaim &
  Kasbon Saya dan panel HR/Finance: kartu kasbon mobile +
  badge nowrap + jadwal + sisa + riwayat potongan per slip +
  riwayat status. Murni tampilan — otorisasi tetap di
  `Hris.Loans` + controller berkas (atasan tidak pernah
  melihat kartu ini).
  """
  use HrisWeb, :html

  alias Hris.Loans
  alias Hris.Loans.{History, Loan, Repayment}
  alias Hris.Payroll

  attr :loan, :map, required: true
  attr :show_employee, :boolean, default: false
  attr :show_history, :boolean, default: false
  attr :id_prefix, :string, default: "loan"
  slot :actions

  @doc "Kartu satu kasbon: nominal, tenor, sisa, jadwal, riwayat potongan."
  def loan_card(assigns) do
    ~H"""
    <article id={"#{@id_prefix}-#{@loan.id}"} class="card bg-base-200 p-4 space-y-2">
      <div class="flex flex-wrap items-start justify-between gap-2">
        <div>
          <p :if={@show_employee} class="font-semibold">
            {@loan.employee.name} ({@loan.employee.employee_code})
          </p>
          <p class="font-semibold">Kasbon {rp(Loan.final_amount(@loan))}</p>
          <p class="text-sm opacity-70">
            Tenor {Loan.final_tenor(@loan)} bulan · mulai potong periode gajian {fmt_date(
              @loan.start_period
            )} · diajukan {fmt_datetime(@loan.inserted_at)} WIB
          </p>
        </div>
        <span class={["badge whitespace-nowrap", status_badge(@loan.status)]}>
          {Loan.status_label(@loan.status)}
        </span>
      </div>

      <p class="flex flex-wrap gap-1 text-sm">
        <span :if={@loan.input_by_hr} class="badge badge-outline whitespace-nowrap">
          Diinput HR atas nama
        </span>
        <span
          :if={@loan.status == "menunggak_jadwal"}
          class="badge badge-error whitespace-nowrap"
        >
          Jadwal memanjang — tanpa denda/bunga
        </span>
        <span
          :if={@loan.writeoff_requested_at && @loan.status in Loan.active_statuses()}
          class="badge badge-warning whitespace-nowrap"
        >
          Penghapusan menunggu persetujuan kedua
        </span>
        <span :if={@loan.exit_settlement_choice} class="badge badge-outline whitespace-nowrap">
          Penyelesaian keluar: {Loan.exit_choice_label(@loan.exit_settlement_choice)}
        </span>
      </p>

      <dl class="grid grid-cols-2 gap-2 text-sm sm:grid-cols-4">
        <div>
          <dt class="opacity-70">Nominal diajukan</dt>
          <dd class="font-semibold tabular-nums">{rp(@loan.amount)}</dd>
        </div>
        <div :if={@loan.approved_amount}>
          <dt class="opacity-70">Nominal disetujui</dt>
          <dd class="font-semibold tabular-nums">{rp(@loan.approved_amount)}</dd>
        </div>
        <div :if={@loan.status in Loan.active_statuses() or @loan.status in ["lunas", "dihapuskan"]}>
          <dt class="opacity-70">Sisa kasbon</dt>
          <dd class="font-semibold tabular-nums" id={"#{@id_prefix}-outstanding-#{@loan.id}"}>
            {rp(@loan.outstanding_amount)}
          </dd>
        </div>
        <div :if={@loan.disbursed_on}>
          <dt class="opacity-70">Tanggal cair</dt>
          <dd>{fmt_date(@loan.disbursed_on)}</dd>
        </div>
        <div :if={@loan.status in Loan.active_statuses()}>
          <dt class="opacity-70">Cicilan berikutnya</dt>
          <dd class="tabular-nums">
            ke-{@loan.installments_paid_count + 1} · {rp(Loans.planned_installment_amount(@loan))}
          </dd>
        </div>
      </dl>

      <p class="text-sm"><span class="opacity-70">Alasan:</span> {@loan.reason}</p>
      <p :if={@loan.change_reason} class="text-sm">
        <span class="opacity-70">Alasan ubah nominal/tenor disetujui:</span> {@loan.change_reason}
      </p>
      <p :if={@loan.rejection_reason} class="text-sm">
        <span class="opacity-70">Alasan penolakan:</span> {@loan.rejection_reason}
      </p>
      <p :if={@loan.cancelled_reason} class="text-sm">
        <span class="opacity-70">Alasan batal:</span> {@loan.cancelled_reason}
      </p>
      <p :if={@loan.disbursement_method} class="text-sm">
        <span class="opacity-70">Metode cair:</span> {@loan.disbursement_method}
      </p>
      <p :if={@loan.extra_next_amount > 0} class="text-sm">
        <span class="opacity-70">Potong lebih besar run berikut:</span>
        {rp(@loan.extra_next_amount)}
        <span :if={@loan.extra_next_reason}>· {@loan.extra_next_reason}</span>
        (tetap tunduk batas 50% Pasal 65)
      </p>
      <p :if={@loan.exit_settlement_note} class="text-sm">
        <span class="opacity-70">Catatan penyelesaian keluar:</span> {@loan.exit_settlement_note}
      </p>
      <p :if={@loan.writeoff_reason && @loan.status in Loan.active_statuses()} class="text-sm">
        <span class="opacity-70">Alasan pengajuan penghapusan:</span> {@loan.writeoff_reason}
      </p>

      <div :if={@loan.status in ["menunggu_kesepakatan", "siap_cair"]} class="text-sm space-y-1">
        <p>
          <span class="opacity-70">Kesepakatan tertulis:</span>
          {Hris.Loans.Config.agreement_mode_label(@loan.agreement_mode || "aplikasi")}
        </p>
        <p :if={@loan.agreement_agreed_at}>
          Persetujuan aplikasi tercatat {fmt_datetime(@loan.agreement_agreed_at)} WIB.
        </p>
        <p :if={@loan.signature_storage_key}>
          Tanda tangan basah sudah diunggah <span :if={@loan.signature_uploaded_at}>
            {fmt_datetime(@loan.signature_uploaded_at)} WIB
          </span>.
        </p>
        <p class="opacity-70">
          Apakah persetujuan elektronik cukup sebagai kesepakatan tertulis
          Pasal 63 menunggu konfirmasi HR/ahli.
        </p>
      </div>

      <p class="flex flex-wrap gap-2 text-sm">
        <a
          :if={@loan.approved_amount}
          href={~p"/kasbon/#{@loan.id}/kesepakatan"}
          id={"#{@id_prefix}-agreement-#{@loan.id}"}
          class="btn btn-outline btn-sm min-h-11"
          target="_blank"
          rel="noopener"
        >
          Unduh Ringkasan Kesepakatan
        </a>
        <a
          :if={@loan.signature_storage_key}
          href={~p"/kasbon/#{@loan.id}/tanda-tangan"}
          id={"#{@id_prefix}-signature-#{@loan.id}"}
          class="btn btn-outline btn-sm min-h-11"
          target="_blank"
          rel="noopener"
        >
          Lihat Tanda Tangan
        </a>
        <a
          :if={@loan.disbursement_proof_storage_key}
          href={~p"/kasbon/#{@loan.id}/bukti-cair"}
          id={"#{@id_prefix}-disbursement-proof-#{@loan.id}"}
          class="btn btn-outline btn-sm min-h-11"
          target="_blank"
          rel="noopener"
        >
          Lihat Bukti Cair
        </a>
      </p>

      <details id={"#{@id_prefix}-schedule-#{@loan.id}"}>
        <summary class="min-h-11 cursor-pointer py-2 text-sm font-medium">
          Jadwal cicilan
        </summary>
        <ul class="space-y-1 text-sm">
          <li :for={row <- Loans.loan_schedule(@loan)} class="tabular-nums">
            Cicilan ke-{row.number} dari {Loan.final_tenor(@loan)} · periode gajian {fmt_date(
              row.period
            )} · {rp(row.amount)} · sisa sesudahnya {rp(row.remaining_after)}
          </li>
        </ul>
        <p class="pt-1 text-sm opacity-70">
          Batas 50% PP 36/2021 Pasal 65 dapat menyusutkan cicilan satu periode;
          selisihnya bergeser ke periode berikutnya, tanpa denda/bunga.
          Definisi pembayaran upah [konfirmasi HR/ahli].
        </p>
      </details>

      <details :if={repayments(@loan) != []} id={"#{@id_prefix}-repayments-#{@loan.id}"}>
        <summary class="min-h-11 cursor-pointer py-2 text-sm font-medium">
          Riwayat potongan & pembayaran
        </summary>
        <ul class="space-y-1 text-sm">
          <li :for={repayment <- repayments(@loan)} id={"#{@id_prefix}-repayment-#{repayment.id}"}>
            {Repayment.kind_label(repayment.kind)}
            <span :if={repayment.installment_number}>
              ke-{repayment.installment_number}
            </span>
            <span :if={repayment.period_payday}>
              · periode gajian {fmt_date(repayment.period_payday)}
            </span>
            <span :if={repayment.paid_on && repayment.kind != "cicilan_payroll"}>
              · {fmt_date(repayment.paid_on)}
            </span>
            · <span class="tabular-nums">{rp(repayment.amount)}</span>
            · {Repayment.status_label(repayment.status)}
            <span :if={repayment.capped} class="badge badge-warning whitespace-nowrap">
              Dikurangi batas 50% Pasal 65
            </span>
            <span :if={repayment.method}>· {repayment.method}</span>
            <a
              :if={repayment.proof_storage_key}
              href={~p"/kasbon/#{@loan.id}/bukti-bayar/#{repayment.id}"}
              id={"#{@id_prefix}-repayment-proof-#{repayment.id}"}
              class="link"
              target="_blank"
              rel="noopener"
            >
              Bukti bayar
            </a>
          </li>
        </ul>
      </details>

      <div :if={@actions != []} class="space-y-3 border-t border-base-300 pt-3">
        {render_slot(@actions)}
      </div>

      <details :if={@show_history} id={"#{@id_prefix}-history-#{@loan.id}"}>
        <summary class="min-h-11 cursor-pointer py-2 text-sm font-medium">Riwayat kasbon</summary>
        <ul class="space-y-1 text-sm">
          <li :for={entry <- history_entries(@loan)}>
            {fmt_datetime(entry.inserted_at)} WIB — {History.event_label(entry.event)}
            <span :if={entry.actor}>oleh {entry.actor.email}</span>
            <span :if={entry.reason}>· {entry.reason}</span>
          </li>
        </ul>
      </details>
    </article>
    """
  end

  defp repayments(%Loan{repayments: repayments}) when is_list(repayments) do
    Enum.sort_by(repayments, &{&1.inserted_at, &1.id})
  end

  defp repayments(_loan), do: []

  defp history_entries(%Loan{history: history}) when is_list(history) do
    Enum.sort_by(history, &{&1.inserted_at, &1.id})
  end

  defp history_entries(_loan), do: []

  defp status_badge(status)
       when status in ["menunggu_pemeriksaan", "menunggu_persetujuan", "menunggu_kesepakatan"],
       do: "badge-warning"

  defp status_badge("siap_cair"), do: "badge-info"
  defp status_badge("aktif"), do: "badge-info"
  defp status_badge("menunggak_jadwal"), do: "badge-error"
  defp status_badge("lunas"), do: "badge-success"
  defp status_badge("ditolak"), do: "badge-error"
  defp status_badge(_other), do: "badge-outline"

  defp rp(amount), do: Payroll.format_rupiah(amount)
  defp fmt_date(%Date{} = date), do: Calendar.strftime(date, "%d/%m/%Y")
  defp fmt_date(_other), do: "-"

  defp fmt_datetime(%DateTime{} = datetime) do
    datetime |> Hris.Attendance.to_jakarta() |> Calendar.strftime("%d/%m/%Y %H.%M")
  end

  defp fmt_datetime(_other), do: "-"

  @doc "Pesan error konteks kasbon untuk LiveView."
  def error_message(:unauthorized), do: "Anda tidak memiliki izin loans.manage untuk kasbon ini."
  def error_message(:not_own_loan), do: "Kasbon ini bukan milik Anda."

  def error_message(:cannot_approve_own),
    do: "Tidak bisa memeriksa/menyetujui/mencairkan kasbon sendiri."

  def error_message(:reviewer_cannot_approve),
    do: "Pemeriksa tidak bisa menjadi penyetuju kedua; perlu loans.manage lain."

  def error_message(:invalid_status), do: "Kasbon ini sudah diproses atau statusnya berubah."
  def error_message(:employee_inactive), do: "Karyawan tidak aktif, kasbon tidak bisa diajukan."
  def error_message(:amount_invalid), do: "Nominal harus angka rupiah lebih dari 0."
  def error_message(:tenor_invalid), do: "Tenor harus jumlah bulan lebih dari 0."

  def error_message(:amount_below_tenor),
    do: "Nominal minimal sebesar tenor (cicilan minimal Rp 1 per bulan)."

  def error_message(:reason_required), do: "Alasan wajib diisi."

  def error_message(:change_reason_required),
    do: "Mengubah nominal/tenor disetujui wajib disertai alasan."

  def error_message(:start_period_invalid), do: "Periode mulai potong tidak valid."

  def error_message({:start_period_past, min_start}),
    do: "Mulai potong paling awal periode gajian #{fmt_date(min_start)}."

  def error_message({:over_max_amount, max}),
    do: "Nominal melebihi batas maksimum kasbon (#{rp(max)})."

  def error_message({:over_max_tenor, max}),
    do: "Tenor melebihi batas maksimum (#{max} bulan)."

  def error_message({:tenure_below_min, min, actual}),
    do: "Masa kerja #{actual} bulan, belum mencapai minimum #{min} bulan."

  def error_message(:basic_salary_not_configured),
    do: "Gaji pokok belum dikonfigurasi, batas kelipatan gaji belum bisa diperiksa. Hubungi HR."

  def error_message({:over_salary_multiple, multiple, max_allowed}),
    do: "Nominal melebihi maks #{Decimal.to_string(multiple)}x gaji pokok (#{rp(max_allowed)})."

  def error_message({:over_max_active, max}),
    do: "Sudah ada #{max} kasbon aktif/berkomitmen bersamaan (batas konfigurasi)."

  def error_message(:agreement_already_agreed), do: "Kesepakatan sudah Anda setujui."
  def error_message(:disbursed_on_invalid), do: "Tanggal cair tidak valid."
  def error_message(:disbursed_on_future), do: "Tanggal cair tidak boleh masa depan."
  def error_message(:paid_on_invalid), do: "Tanggal bayar tidak valid."
  def error_message(:paid_on_future), do: "Tanggal bayar tidak boleh masa depan."
  def error_message(:method_required), do: "Metode cair/bayar wajib diisi."

  def error_message({:over_outstanding, outstanding}),
    do: "Nominal melebihi sisa kasbon (#{rp(outstanding)})."

  def error_message(:installment_in_draft_run),
    do:
      "Cicilan sedang menunggu di run payroll draf; pembayaran/penghapusan " <>
        "menunggu run terbit atau cicilan dilepas supaya tidak dobel potong."

  def error_message(:no_writeoff_request), do: "Belum ada pengajuan penghapusan."

  def error_message(:writeoff_already_requested),
    do: "Penghapusan sudah diajukan, menunggu persetujuan kedua."

  def error_message(:writeoff_requester_cannot_approve),
    do: "Pengaju penghapusan tidak bisa menyetujui sendiri; perlu loans.manage kedua."

  def error_message(:exit_choice_invalid), do: "Pilihan penyelesaian keluar tidak valid."
  def error_message(:exit_note_required), do: "Catatan penyelesaian keluar wajib diisi."

  def error_message(:storage_not_configured),
    do:
      "Penyimpanan berkas belum terkonfigurasi di produksi, unggahan diblokir. " <>
        "Hubungi admin untuk memasang secret R2_*."

  def error_message(:document_file_required), do: "Berkas wajib dipilih."

  def error_message(:document_invalid_type),
    do: "Format berkas harus jpg, png, webp, atau PDF (ekstensi dan tipe harus cocok)."

  def error_message(:document_content_mismatch),
    do: "Isi berkas tidak cocok dengan formatnya; berkas ditolak."

  def error_message(:document_too_large), do: "Berkas maks 10 MB."

  def error_message({:storage_failed, _reason}),
    do: "Berkas gagal disimpan ke storage, coba lagi."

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

  def error_message(_other), do: "Memproses kasbon gagal, coba lagi."
end
