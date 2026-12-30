defmodule Hris.Authorization do
  @moduledoc """
  RBAC Sprint 10: daftar izin tetap di kode, matriks role -> izin di
  database (`roles` + `role_permissions`).

  Hierarki: System Admin (`system_admin`) di atas semua menu +
  Setting, izinnya tidak bisa dikurangi. HR/Atasan/Karyawan dan role
  custom hanya punya izin yang dipilih System Admin di matriks.
  Sisi karyawan/atasan (data sendiri, bawahan langsung) tetap
  mengikuti hubungan karyawan, bukan izin modul di sini.
  """

  import Ecto.Query

  alias Hris.Accounts.{Role, User}
  alias Hris.Repo

  # {permission, label Indonesia, grup}
  @permissions [
    {"dashboard.view", "Lihat dashboard HR", "Dashboard"},
    {"employees.view", "Lihat data karyawan", "Karyawan"},
    {"employees.create", "Tambah karyawan", "Karyawan"},
    {"employees.update", "Ubah karyawan", "Karyawan"},
    {"employees.delete", "Hapus karyawan", "Karyawan"},
    {"employees.import", "Impor karyawan CSV", "Karyawan"},
    {"departments.manage", "Kelola departemen & jabatan", "Karyawan"},
    {"shifts.manage", "Kelola shift", "Shift & Jadwal"},
    {"schedules.manage", "Kelola jadwal", "Shift & Jadwal"},
    {"attendance.view", "Lihat rekap absensi", "Absensi"},
    {"attendance.correct", "Setujui/tolak koreksi absensi", "Absensi"},
    {"overtime.view", "Lihat antrean lembur tahap HR", "Lembur"},
    {"overtime.approve_hr", "Setujui/tolak lembur tahap HR", "Lembur"},
    {"leave.view", "Lihat antrean cuti tahap HR", "Cuti"},
    {"leave.approve_hr", "Setujui/tolak cuti tahap HR", "Cuti"},
    {"daily21.view", "Lihat pemantauan Harian 21 hari", "Harian"},
    {"payroll.view", "Lihat penggajian", "Penggajian"},
    {"payroll.manage", "Kelola run & koreksi slip draf", "Penggajian"},
    {"payroll.publish", "Terbitkan penggajian", "Penggajian"},
    {"payroll.approve", "Setujui/tolak periode payroll sebelum diterbitkan", "Penggajian"},
    {"payroll.rates", "Kelola tarif lembur", "Penggajian"},
    {"salary_config.manage", "Kelola konfigurasi gaji", "Penggajian"},
    {"payroll.tax", "Lihat & kelola data pajak karyawan (PTKP, klasifikasi, NPWP, saldo awal)",
     "Penggajian"},
    {"reports.export", "Unduh laporan (absensi, lembur, cuti, karyawan, Harian 21)", "Laporan"},
    {"reports.export_payroll", "Unduh laporan payroll (memuat gaji)", "Laporan"},
    {"reports.export_appraisal", "Unduh laporan appraisal (memuat nilai)", "Laporan"},
    {"documents.view", "Lihat & unduh dokumen karyawan", "Dokumen"},
    {"documents.manage", "Upload/ganti/hapus dokumen karyawan", "Dokumen"},
    {"recruitment.view", "Lihat lowongan & pelamar", "Rekrutmen"},
    {"recruitment.manage", "Kelola lowongan, pipeline, offer, konversi", "Rekrutmen"},
    {"appraisal.view", "Lihat siklus, peserta, dan hasil appraisal", "Appraisal"},
    {"appraisal.manage", "Kelola template/siklus, kalibrasi, terbitkan appraisal", "Appraisal"},
    {"training.view", "Lihat katalog, jadwal, peserta, riwayat, kepatuhan, biaya pelatihan",
     "Pelatihan"},
    {"training.manage", "Kelola katalog/sesi/peserta/kehadiran/penyelesaian/sertifikat pelatihan",
     "Pelatihan"},
    {"onboarding.view", "Lihat onboarding karyawan", "Onboarding"},
    {"onboarding.manage", "Kelola template & onboarding karyawan", "Onboarding"},
    {"offboarding.view", "Lihat offboarding karyawan", "Offboarding"},
    {"offboarding.manage", "Kelola template & offboarding karyawan, lihat rincian alasan keluar",
     "Offboarding"},
    {"shift_swaps.view", "Lihat semua pengajuan tukar shift + panel + laporan", "Tukar Shift"},
    {"shift_swaps.manage", "Batalkan/tolak tukar shift atas nama HR, nilai jalur tanpa atasan",
     "Tukar Shift"},
    {"k3.report", "Laporkan insiden/near-miss/kondisi tidak aman K3 + Laporan Saya", "K3"},
    {"k3.view", "Lihat statistik & daftar ringkas K3 + panel (tanpa rincian korban)", "K3"},
    {"k3.manage", "Triase/investigasi/CAPA/tutup laporan K3, lihat rincian korban/foto/pelapor",
     "K3"},
    # Sprint 24 FR-24/25: reimbursement + fondasi kasbon (43 -> 45).
    {"reimbursement.manage", "Kelola kategori, periksa/setujui/cairkan klaim reimbursement",
     "Reimbursement & Kasbon"},
    {"loans.manage", "Kelola kasbon/pinjaman karyawan (FR-25)", "Reimbursement & Kasbon"}
  ]

  @permission_keys Enum.map(@permissions, &elem(&1, 0))

  @builtin_roles [
    {"system_admin", "System Admin"},
    {"hr", "HR"},
    {"atasan", "Atasan"},
    {"karyawan", "Karyawan"}
  ]

  @doc "Semua izin yang bisa diberikan lewat matriks: [{key, label, grup}]."
  def permissions, do: @permissions

  def permission_keys, do: @permission_keys

  def permission_label(key) do
    case List.keyfind(@permissions, key, 0) do
      {^key, label, _group} -> label
      nil -> key
    end
  end

  def builtin_roles, do: @builtin_roles

  @doc """
  Izin bawaan per slug role bawaan. Sprint 22 FR-20: HR bawaan
  semua KECUALI `payroll.approve` (pemisahan tugas maker-checker;
  database baru tidak mengulang HR setara System Admin). Role HR
  live tidak dikurangi migrasi — itu keputusan System Admin di
  matriks.
  """
  def default_permissions("system_admin"), do: @permission_keys
  def default_permissions("hr"), do: @permission_keys -- ["payroll.approve"]
  # K3 (FR-19 Sprint 21): semua karyawan/atasan boleh melapor.
  def default_permissions(slug) when slug in ["atasan", "karyawan"], do: ["k3.report"]
  def default_permissions(_slug), do: []

  @doc "Slug role user (nil bila role belum ter-load dan tidak ada di DB)."
  def role_slug(%User{role: %Role{slug: slug}}), do: slug

  def role_slug(%User{role_id: role_id}) when is_integer(role_id) do
    Repo.one(from r in Role, where: r.id == ^role_id, select: r.slug)
  end

  def role_slug(_user), do: nil

  def system_admin?(%User{} = user), do: role_slug(user) == "system_admin"
  def system_admin?(_), do: false

  @doc """
  True bila user aktif dan punya izin. System Admin selalu true
  (termasuk "setting.manage" yang tidak ada di matriks). User
  nonaktif/menunggu/ditolak selalu false.
  """
  def can?(%User{status: "aktif"} = user, permission) when is_binary(permission) do
    cond do
      system_admin?(user) -> true
      permission == "setting.manage" -> false
      true -> permission in permission_keys_for(user)
    end
  end

  def can?(_user, _permission), do: false

  @doc "Daftar permission key milik user (dari preload bila ada, else query)."
  def permission_keys_for(%User{role: %Role{permissions: permissions}})
      when is_list(permissions) do
    Enum.map(permissions, & &1.permission)
  end

  def permission_keys_for(%User{role_id: role_id}) when is_integer(role_id) do
    Repo.all(
      from rp in Hris.Accounts.RolePermission,
        where: rp.role_id == ^role_id,
        select: rp.permission
    )
  end

  def permission_keys_for(_user), do: []

  @doc "Preload role + permissions untuk user (dipakai jalur auth/layout)."
  def preload_user(%User{} = user), do: Repo.preload(user, role: :permissions)
  def preload_user(nil), do: nil

  @doc """
  Semua user aktif pemegang `permission` (Sprint 12 FR-10, penerima
  notifikasi berbasis permission): termasuk role custom dan System
  Admin (yang selalu punya semua izin). Unik per user.
  """
  def users_with_permission(permission) when is_binary(permission) do
    Repo.all(
      from u in User,
        join: r in Role,
        on: r.id == u.role_id,
        left_join: rp in Hris.Accounts.RolePermission,
        on: rp.role_id == r.id and rp.permission == ^permission,
        where: u.status == "aktif" and (r.slug == "system_admin" or not is_nil(rp.id)),
        distinct: true,
        order_by: [asc: u.id]
    )
  end

  @doc """
  Semua user aktif dengan slug role di `slugs` (Sprint 12 FR-10:
  penerima pengingat kontrak/probation/carryover memakai role
  `hr`/`system_admin` sampai permission dokumen lahir Sprint 13).
  """
  def users_with_role_slugs(slugs) when is_list(slugs) do
    Repo.all(
      from u in User,
        join: r in Role,
        on: r.id == u.role_id,
        where: u.status == "aktif" and r.slug in ^slugs,
        distinct: true,
        order_by: [asc: u.id]
    )
  end
end
