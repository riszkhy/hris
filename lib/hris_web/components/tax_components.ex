defmodule HrisWeb.TaxComponents do
  @moduledoc """
  Rincian PPh 21 slip (Sprint 19 FR-17 §6): dipakai layar HR
  payroll dan Slip Gaji Saya karyawan supaya angka + bahasanya
  sama. Jan–Nov tarif efektif (TER); masa terakhir ringkasan
  setahun; pengembalian kelebihan tampil sebagai penambah.
  """
  use Phoenix.Component

  alias Hris.Payroll
  alias Hris.Payroll.{Payslip, Tax}

  attr :slip, Payslip, required: true
  attr :id, :string, default: "pph21-detail"

  def payslip_tax_detail(assigns) do
    ~H"""
    <div id={@id} class="space-y-1 text-sm">
      <p class="font-semibold">
        Rincian PPh 21 — {Payslip.pph21_method_label(@slip.pph21_method)}
        <span :if={@slip.pph21_override} class="badge badge-warning">Override manual HR</span>
        <span :if={@slip.tax_final_period} class="badge badge-outline">Masa pajak terakhir</span>
      </p>

      <p :if={@slip.pph21_method == "manual_lama"} class="text-base-content/70">
        Slip lama: PPh 21 isian manual HR, tidak dihitung ulang sistem.
      </p>

      <p :if={is_nil(@slip.pph21_method)} class="text-error">
        PPh 21 belum dihitung: data pajak karyawan belum lengkap.
      </p>

      <div :if={@slip.pph21_method in ["ter_bulanan", "ter_harian", "rekonsiliasi"]}>
        <p>
          Bruto pajak {rp(@slip.tax_gross_amount)} (bruto slip {rp(@slip.gross_amount)} +
          iuran perusahaan JKK/JKM/Kesehatan).
        </p>
        <p :if={@slip.tax_ptkp_status}>
          Status PTKP {Tax.ptkp_label(@slip.tax_ptkp_status)} · kategori TER {@slip.ter_category}
          <span :if={@slip.ter_rate_bp}>· tarif {Tax.format_rate_bp(@slip.ter_rate_bp)}</span>
          <span :if={@slip.tax_class}>· {Tax.tax_class_label(@slip.tax_class)}</span>
        </p>
        <p :if={@slip.tax_npwp_surcharge}>
          Tarif 20% lebih tinggi diterapkan (tanpa NPWP/NIK valid).
        </p>

        <div :if={@slip.pph21_method == "rekonsiliasi"} id={"#{@id}-annual"} class="space-y-1">
          <p class="font-medium">Hitung ulang setahun (masa pajak terakhir):</p>
          <ul class="list-disc ps-5">
            <li>
              Bruto setahun {rp(@slip.tax_annual_gross)}
              <span :if={@slip.tax_opening_included}>(termasuk saldo awal tercatat)</span>
              <span :if={not @slip.tax_opening_included}>(tanpa saldo awal tercatat)</span>
            </li>
            <li>
              Biaya jabatan {rp(@slip.tax_position_cost)} ({@slip.tax_months_worked} bulan bekerja)
            </li>
            <li>Iuran JHT/JP karyawan {rp(@slip.tax_employee_contributions)}</li>
            <li>Zakat via pemberi kerja {rp(@slip.tax_zakat)}</li>
            <li>PTKP {rp(@slip.tax_ptkp_amount)} · PKP {rp(@slip.tax_pkp)}</li>
            <li>PPh 21 setahun {rp(@slip.tax_annual_pph21)}</li>
            <li>Sudah dipotong masa sebelumnya {rp(@slip.tax_previously_withheld)}</li>
          </ul>
        </div>

        <p :if={@slip.pph21_amount < 0} class="font-semibold text-success">
          Pengembalian PPh 21 {rp(-@slip.pph21_amount)} (kelebihan potong, menambah gaji bersih)
        </p>
        <p :if={@slip.pph21_amount >= 0}>
          PPh 21 dipotong <span class="font-semibold">{rp(@slip.pph21_amount)}</span>
        </p>
        <p :if={@slip.pph21_override and @slip.pph21_calculated != @slip.pph21_amount}>
          Hasil hitungan sistem {rp(@slip.pph21_calculated)}; yang dipotong hasil override HR
          beralasan (lihat audit koreksi).
        </p>
        <p class="text-base-content/70">
          Jan–Nov memakai tarif efektif (TER); Desember / bulan berhenti dihitung ulang setahun,
          jadi potongan masa terakhir bisa berbeda dari bulan sebelumnya.
        </p>
      </div>
    </div>
    """
  end

  defp rp(nil), do: "—"
  defp rp(amount), do: Payroll.format_rupiah(amount)
end
