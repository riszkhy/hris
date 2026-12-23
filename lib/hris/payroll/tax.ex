defmodule Hris.Payroll.Tax do
  @moduledoc """
  Mesin PPh 21 murni (Sprint 19 FR-17): TER bulanan PP 58/2023,
  TER harian, rekonsiliasi masa terakhir Pasal 17 UU PPh.

  Tabel TER ditranskrip dari Lampiran PP 58/2023 teks PDF resmi
  (JDIH Kemenkeu) dan dicocokkan penuh dengan tabel pembanding
  23 Des 2026 (verifikasi ganda oleh parent). Format lapisan
  `{batas_atas_bruto_sebulan, tarif_basis_poin}`; `nil` = lapisan
  teratas tanpa batas. Tarif dalam basis poin (25 = 0,25%).

  Fungsi di modul ini tidak menyentuh database supaya contoh resmi
  PMK 168/2023 / DJP dapat diuji persis. Semua nominal rupiah bulat;
  pembulatan setengah ke atas pada hasil akhir potongan; PKP
  dibulatkan ke bawah ke ribuan penuh sebelum tarif Pasal 17.
  """

  @ter_version "PP58-2023"
  @ter_effective_on ~D[2024-01-01]

  # Kategori A (44 lapisan): TK/0, TK/1, K/0.
  @ter_a [
    {5_400_000, 0},
    {5_650_000, 25},
    {5_950_000, 50},
    {6_300_000, 75},
    {6_750_000, 100},
    {7_500_000, 125},
    {8_550_000, 150},
    {9_650_000, 175},
    {10_050_000, 200},
    {10_350_000, 225},
    {10_700_000, 250},
    {11_050_000, 300},
    {11_600_000, 350},
    {12_500_000, 400},
    {13_750_000, 500},
    {15_100_000, 600},
    {16_950_000, 700},
    {19_750_000, 800},
    {24_150_000, 900},
    {26_450_000, 1_000},
    {28_000_000, 1_100},
    {30_050_000, 1_200},
    {32_400_000, 1_300},
    {35_400_000, 1_400},
    {39_100_000, 1_500},
    {43_850_000, 1_600},
    {47_800_000, 1_700},
    {51_400_000, 1_800},
    {56_300_000, 1_900},
    {62_200_000, 2_000},
    {68_600_000, 2_100},
    {77_500_000, 2_200},
    {89_000_000, 2_300},
    {103_000_000, 2_400},
    {125_000_000, 2_500},
    {157_000_000, 2_600},
    {206_000_000, 2_700},
    {337_000_000, 2_800},
    {454_000_000, 2_900},
    {550_000_000, 3_000},
    {695_000_000, 3_100},
    {910_000_000, 3_200},
    {1_400_000_000, 3_300},
    {nil, 3_400}
  ]

  # Kategori B (40 lapisan): TK/2, TK/3, K/1, K/2.
  @ter_b [
    {6_200_000, 0},
    {6_500_000, 25},
    {6_850_000, 50},
    {7_300_000, 75},
    {9_200_000, 100},
    {10_750_000, 150},
    {11_250_000, 200},
    {11_600_000, 250},
    {12_600_000, 300},
    {13_600_000, 400},
    {14_950_000, 500},
    {16_400_000, 600},
    {18_450_000, 700},
    {21_850_000, 800},
    {26_000_000, 900},
    {27_700_000, 1_000},
    {29_350_000, 1_100},
    {31_450_000, 1_200},
    {33_950_000, 1_300},
    {37_100_000, 1_400},
    {41_100_000, 1_500},
    {45_800_000, 1_600},
    {49_500_000, 1_700},
    {53_800_000, 1_800},
    {58_500_000, 1_900},
    {64_000_000, 2_000},
    {71_000_000, 2_100},
    {80_000_000, 2_200},
    {93_000_000, 2_300},
    {109_000_000, 2_400},
    {129_000_000, 2_500},
    {163_000_000, 2_600},
    {211_000_000, 2_700},
    {374_000_000, 2_800},
    {459_000_000, 2_900},
    {555_000_000, 3_000},
    {704_000_000, 3_100},
    {957_000_000, 3_200},
    {1_405_000_000, 3_300},
    {nil, 3_400}
  ]

  # Kategori C (41 lapisan): K/3.
  @ter_c [
    {6_600_000, 0},
    {6_950_000, 25},
    {7_350_000, 50},
    {7_800_000, 75},
    {8_850_000, 100},
    {9_800_000, 125},
    {10_950_000, 150},
    {11_200_000, 175},
    {12_050_000, 200},
    {12_950_000, 300},
    {14_150_000, 400},
    {15_550_000, 500},
    {17_050_000, 600},
    {19_500_000, 700},
    {22_700_000, 800},
    {26_600_000, 900},
    {28_100_000, 1_000},
    {30_100_000, 1_100},
    {32_600_000, 1_200},
    {35_400_000, 1_300},
    {38_900_000, 1_400},
    {43_000_000, 1_500},
    {47_400_000, 1_600},
    {51_200_000, 1_700},
    {55_800_000, 1_800},
    {60_400_000, 1_900},
    {66_700_000, 2_000},
    {74_500_000, 2_100},
    {83_200_000, 2_200},
    {95_600_000, 2_300},
    {110_000_000, 2_400},
    {134_000_000, 2_500},
    {169_000_000, 2_600},
    {221_000_000, 2_700},
    {390_000_000, 2_800},
    {463_000_000, 2_900},
    {561_000_000, 3_000},
    {709_000_000, 3_100},
    {965_000_000, 3_200},
    {1_419_000_000, 3_300},
    {nil, 3_400}
  ]

  @ptkp_statuses ~w(tk0 tk1 tk2 tk3 k0 k1 k2 k3)
  @tax_classes ~w(pegawai_tetap tidak_tetap_bulanan tidak_tetap_harian)
  @npwp_statuses ~w(valid tidak_ada belum_dicek)

  # Tarif Pasal 17 ayat (1) huruf a UU PPh: {batas_atas_pkp, tarif_bp}.
  @pasal17 [
    {60_000_000, 500},
    {250_000_000, 1_500},
    {500_000_000, 2_500},
    {5_000_000_000, 3_000},
    {nil, 3_500}
  ]

  def ter_version, do: @ter_version
  def ter_effective_on, do: @ter_effective_on
  def ptkp_statuses, do: @ptkp_statuses
  def tax_classes, do: @tax_classes
  def npwp_statuses, do: @npwp_statuses

  @doc "Tabel TER satu kategori (\"A\"/\"B\"/\"C\"), untuk test batas lapisan."
  def ter_table("A"), do: @ter_a
  def ter_table("B"), do: @ter_b
  def ter_table("C"), do: @ter_c

  @doc "Kategori TER dari status PTKP awal tahun (Lampiran PP 58/2023)."
  def category(status) when status in ~w(tk0 tk1 k0), do: "A"
  def category(status) when status in ~w(tk2 tk3 k1 k2), do: "B"
  def category("k3"), do: "C"

  @doc """
  Nilai PTKP setahun (PMK 101/PMK.010/2016): Rp54.000.000 diri
  sendiri + Rp4.500.000 kawin + Rp4.500.000 per tanggungan (maks 3).
  """
  def ptkp_amount(status) when status in @ptkp_statuses do
    {married?, dependents} =
      case status do
        "tk" <> n -> {false, String.to_integer(n)}
        "k" <> n -> {true, String.to_integer(n)}
      end

    54_000_000 + if(married?, do: 4_500_000, else: 0) + dependents * 4_500_000
  end

  def ptkp_label(status) when status in @ptkp_statuses do
    case status do
      "tk" <> n -> "TK/#{n}"
      "k" <> n -> "K/#{n}"
    end
  end

  def tax_class_label("pegawai_tetap"), do: "Pegawai tetap (pajak)"
  def tax_class_label("tidak_tetap_bulanan"), do: "Tidak tetap, dibayar bulanan"
  def tax_class_label("tidak_tetap_harian"), do: "Tidak tetap, dibayar harian"
  def tax_class_label(other), do: other

  def npwp_status_label("valid"), do: "NPWP/NIK valid"
  def npwp_status_label("tidak_ada"), do: "Tidak ada NPWP/NIK valid"
  def npwp_status_label("belum_dicek"), do: "Belum dicek"
  def npwp_status_label(other), do: other

  @doc "Usulan klasifikasi pajak dari status HR (wajib dikonfirmasi HR)."
  def suggested_tax_class("harian"), do: "tidak_tetap_bulanan"
  def suggested_tax_class(_status), do: "pegawai_tetap"

  @doc "Tarif TER (basis poin) untuk bruto sebulan pada kategori."
  def ter_rate_bp(category, gross) when is_integer(gross) and gross >= 0 do
    {_upper, rate_bp} =
      Enum.find(ter_table(category), fn
        {nil, _rate} -> true
        {upper, _rate} -> gross <= upper
      end)

    rate_bp
  end

  @doc """
  PPh 21 TER bulanan: `bruto_pajak × TER(kategori status PTKP)`.

  Opsi: `:npwp_status` dan `:surcharge_enabled` — tarif ×120% tanpa
  NPWP/NIK valid hanya diterapkan bila flag konfigurasi menyala
  (default mati, menunggu konfirmasi konsultan pajak, §5.5).
  """
  def monthly(gross, ptkp_status, opts \\ [])
      when is_integer(gross) and gross >= 0 and ptkp_status in @ptkp_statuses do
    category = category(ptkp_status)
    rate_bp = ter_rate_bp(category, gross)
    surcharge? = surcharge?(opts)

    %{
      method: "ter_bulanan",
      category: category,
      rate_bp: rate_bp,
      amount: apply_rate(gross, rate_bp, surcharge?),
      surcharge_applied: surcharge?
    }
  end

  @doc """
  PPh 21 TER harian (pegawai tidak tetap tidak dibayar bulanan):
  bruto sehari ≤ Rp450.000 → 0%; ≤ Rp2.500.000 → 0,5%;
  di atasnya tarif Pasal 17 atas 50% bruto sehari.
  """
  def daily(gross_per_day, opts \\ [])
      when is_integer(gross_per_day) and gross_per_day >= 0 do
    surcharge? = surcharge?(opts)

    {rate_bp, base_amount} =
      cond do
        gross_per_day <= 450_000 -> {0, 0}
        gross_per_day <= 2_500_000 -> {50, apply_rate(gross_per_day, 50, false)}
        true -> {nil, pasal17(div(gross_per_day, 2))}
      end

    %{
      method: "ter_harian",
      category: nil,
      rate_bp: rate_bp,
      amount: if(surcharge?, do: round_half_up_div(base_amount * 120, 100), else: base_amount),
      surcharge_applied: surcharge?
    }
  end

  @doc "Pajak Pasal 17 atas PKP (sudah dibulatkan ke bawah ribuan oleh pemanggil)."
  def pasal17(pkp) when is_integer(pkp) and pkp <= 0, do: 0

  def pasal17(pkp) when is_integer(pkp) do
    {tax, _lower} =
      Enum.reduce(@pasal17, {0, 0}, fn {upper, rate_bp}, {tax, lower} ->
        taxable_in_bracket =
          cond do
            pkp <= lower -> 0
            is_nil(upper) -> pkp - lower
            true -> min(pkp, upper) - lower
          end

        {tax + div(taxable_in_bracket * rate_bp, 10_000), upper || pkp}
      end)

    tax
  end

  @doc """
  Rekonsiliasi masa pajak terakhir pegawai tetap (Desember / bulan
  berhenti). Masukan (semua integer rupiah):

    * `:annual_gross` — bruto pajak setahun termasuk masa ini +
      saldo awal
    * `:months_worked` — bulan bekerja setahun (maks 12, untuk
      batas biaya jabatan)
    * `:employee_contributions` — iuran JHT/JP porsi karyawan
      setahun + saldo awal
    * `:zakat` — zakat via pemberi kerja setahun (isian HR)
    * `:ptkp_status`
    * `:previously_withheld` — PPh 21 sudah dipotong masa
      sebelumnya + saldo awal

  Hasil `amount` boleh negatif = kelebihan potong yang wajib
  dikembalikan ke karyawan (PMK 168/2023 Pasal 21).
  """
  def reconciliation(input) when is_map(input) do
    annual_gross = Map.fetch!(input, :annual_gross)
    months = input |> Map.fetch!(:months_worked) |> min(12) |> max(0)
    contributions = Map.get(input, :employee_contributions, 0)
    zakat = Map.get(input, :zakat, 0)
    ptkp = ptkp_amount(Map.fetch!(input, :ptkp_status))
    previously = Map.get(input, :previously_withheld, 0)
    surcharge? = surcharge?(Map.get(input, :opts, []))

    position_cost = min(round_half_up_div(annual_gross * 5, 100), 500_000 * months)
    net = annual_gross - position_cost - contributions - zakat
    pkp = net |> Kernel.-(ptkp) |> max(0) |> floor_to_thousand()
    annual_tax_base = pasal17(pkp)

    annual_tax =
      if surcharge?,
        do: round_half_up_div(annual_tax_base * 120, 100),
        else: annual_tax_base

    %{
      method: "rekonsiliasi",
      category: category(Map.fetch!(input, :ptkp_status)),
      rate_bp: nil,
      amount: annual_tax - previously,
      annual_gross: annual_gross,
      position_cost: position_cost,
      employee_contributions: contributions,
      zakat: zakat,
      ptkp_amount: ptkp,
      pkp: pkp,
      annual_tax: annual_tax,
      previously_withheld: previously,
      months_worked: months,
      surcharge_applied: surcharge?
    }
  end

  @doc "Format tarif basis poin: 150 -> \"1,5%\", 25 -> \"0,25%\", 0 -> \"0%\"."
  def format_rate_bp(nil), do: "—"

  def format_rate_bp(bp) when is_integer(bp) do
    whole = div(bp, 100)
    fraction = rem(bp, 100)

    cond do
      fraction == 0 -> "#{whole}%"
      rem(fraction, 10) == 0 -> "#{whole},#{div(fraction, 10)}%"
      true -> "#{whole},#{String.pad_leading(Integer.to_string(fraction), 2, "0")}%"
    end
  end

  defp surcharge?(opts) do
    Keyword.get(opts, :npwp_status) == "tidak_ada" and
      Keyword.get(opts, :surcharge_enabled, false)
  end

  # bruto × tarif_bp/10.000, opsional ×120% sebelum pembulatan
  # setengah ke atas (UU PPh Pasal 21 ayat (5a)).
  defp apply_rate(gross, rate_bp, false), do: round_half_up_div(gross * rate_bp, 10_000)

  defp apply_rate(gross, rate_bp, true),
    do: round_half_up_div(gross * rate_bp * 120, 1_000_000)

  defp round_half_up_div(numerator, denominator) when numerator >= 0 do
    div(numerator * 2 + denominator, denominator * 2)
  end

  defp floor_to_thousand(amount), do: div(amount, 1_000) * 1_000
end
