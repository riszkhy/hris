defmodule Hris.AttendanceTest do
  use Hris.DataCase, async: false

  import Hris.AttendanceFixtures
  import Hris.EmployeesFixtures

  alias Hris.Attendance
  alias Hris.Attendance.{Gps, Storage}

  setup do
    # Pastikan konfigurasi pabrik bersih antar-test (OI-11 TBD).
    previous = Application.get_env(:hris, :factory)
    Application.put_env(:hris, :factory, lat: nil, lng: nil, radius_m: nil)
    on_exit(fn -> Application.put_env(:hris, :factory, previous) end)
    :ok
  end

  defp configure_factory(lat, lng, radius) do
    Application.put_env(:hris, :factory, lat: lat, lng: lng, radius_m: radius)
  end

  describe "zona waktu Asia/Jakarta" do
    test "konversi UTC <-> Jakarta offset +7" do
      utc = ~U[2026-12-14 00:10:00Z]
      assert Attendance.to_jakarta(utc) == ~N[2026-12-14 07:10:00]
      assert Attendance.jakarta_to_utc(~N[2026-12-14 07:10:00]) == utc
      assert Attendance.jakarta_today(~U[2026-12-14 17:30:00Z]) == ~D[2026-12-15]
    end

    test "tetap jalan saat time zone database tidak tersedia (tzdata belum start saat bootstrap)" do
      previous = Application.get_env(:elixir, :time_zone_database)
      Application.put_env(:elixir, :time_zone_database, Hris.UnavailableTimeZoneDatabase)
      on_exit(fn -> Application.put_env(:elixir, :time_zone_database, previous) end)

      utc = ~U[2026-12-14 17:30:00Z]
      assert Attendance.to_jakarta(utc) == ~N[2026-12-15 00:30:00]
      assert Attendance.jakarta_today(utc) == ~D[2026-12-15]
      assert Attendance.jakarta_to_utc(~N[2026-12-15 00:30:00]) == utc
      assert Attendance.format_jakarta_time(utc) == "00.30"
    end
  end

  describe "check-in (FR-03, UAT-02)" do
    test "07.10 tepat waktu, 07.11 terlambat (batas toleransi 10 menit)" do
      %{employee: e1} = employee_with_pagi_shift()

      assert {:ok, attendance} =
               Attendance.check_in(e1, %{
                 gps_lat: -7.75,
                 gps_lng: 110.37,
                 selfie: selfie_fixture(),
                 now: jakarta_utc(~D[2026-12-14], ~T[07:10:00])
               })

      assert attendance.status == "tepat_waktu"
      assert attendance.attendance_date == ~D[2026-12-14]
      assert attendance.check_in_at == ~U[2026-12-14 00:10:00Z]
      assert attendance.selfie_key =~ "selfies/#{e1.id}/2026-12-14/"
      assert {:ok, _binary, "image/jpeg"} = Storage.fetch(attendance.selfie_key)

      %{employee: e2} = employee_with_pagi_shift()

      assert {:ok, late} =
               Attendance.check_in(e2, %{
                 gps_lat: -7.75,
                 gps_lng: 110.37,
                 selfie: selfie_fixture(),
                 now: jakarta_utc(~D[2026-12-14], ~T[07:11:00])
               })

      assert late.status == "terlambat"
    end

    test "GPS belum dikonfigurasi: dicatat not_configured, check-in diizinkan" do
      %{employee: employee} = employee_with_pagi_shift()
      attendance = check_in_fixture(employee)

      assert attendance.gps_status == "not_configured"
      assert attendance.gps_valid == nil
      assert attendance.gps_lat == -7.75
      refute Gps.configured?()
    end

    test "GPS terkonfigurasi: di dalam radius valid, di luar ditolak" do
      configure_factory(-7.75, 110.37, 200)
      %{employee: inside} = employee_with_pagi_shift()

      assert {:ok, attendance} =
               Attendance.check_in(inside, %{
                 gps_lat: -7.7505,
                 gps_lng: 110.3705,
                 selfie: selfie_fixture(),
                 now: jakarta_utc(~D[2026-12-14], ~T[07:05:00])
               })

      assert attendance.gps_status == "valid"
      assert attendance.gps_valid == true
      assert attendance.gps_distance_m < 200

      %{employee: outside} = employee_with_pagi_shift()

      assert {:error, :outside_factory_area} =
               Attendance.check_in(outside, %{
                 # ~11 km dari titik pabrik contoh test
                 gps_lat: -7.65,
                 gps_lng: 110.37,
                 selfie: selfie_fixture(),
                 now: jakarta_utc(~D[2026-12-14], ~T[07:05:00])
               })

      assert Attendance.list_for_employee(outside.id) == []
    end

    test "tanpa GPS / tanpa selfie / selfie bukan gambar ditolak" do
      %{employee: employee} = employee_with_pagi_shift()
      now = jakarta_utc(~D[2026-12-14], ~T[07:05:00])

      assert {:error, :gps_required} =
               Attendance.check_in(employee, %{selfie: selfie_fixture(), now: now})

      assert {:error, :selfie_required} =
               Attendance.check_in(employee, %{gps_lat: -7.75, gps_lng: 110.37, now: now})

      assert {:error, :selfie_invalid_type} =
               Attendance.check_in(employee, %{
                 gps_lat: -7.75,
                 gps_lng: 110.37,
                 selfie: %{binary: "bukan gambar", content_type: "application/pdf"},
                 now: now
               })

      assert {:error, :selfie_too_large} =
               Attendance.check_in(employee, %{
                 gps_lat: -7.75,
                 gps_lng: 110.37,
                 selfie: %{
                   binary: :binary.copy(<<0>>, Storage.max_bytes() + 1),
                   content_type: "image/png"
                 },
                 now: now
               })
    end

    test "check-in ganda pada tanggal shift sama ditolak" do
      %{employee: employee} = employee_with_pagi_shift()
      _first = check_in_fixture(employee)

      assert {:error, :already_checked_in} =
               Attendance.check_in(employee, %{
                 gps_lat: -7.75,
                 gps_lng: 110.37,
                 selfie: selfie_fixture(),
                 now: jakarta_utc(~D[2026-12-14], ~T[08:00:00])
               })

      assert length(Attendance.list_for_employee(employee.id)) == 1
    end

    test "tanpa penugasan shift ditolak dengan jelas" do
      employee = employee_fixture()

      assert {:error, :no_shift_assignment} =
               Attendance.check_in(employee, %{
                 gps_lat: -7.75,
                 gps_lng: 110.37,
                 selfie: selfie_fixture(),
                 now: jakarta_utc(~D[2026-12-14], ~T[07:05:00])
               })
    end

    test "shift malam: atribusi tanggal mulai, check-out lewat tengah malam satu absensi" do
      employee = employee_fixture()
      [_pagi, _sore, malam] = Hris.Scheduling.seed_production_shifts!()

      {:ok, _assignment} =
        Hris.Scheduling.create_assignment(%{
          employee_id: employee.id,
          shift_id: malam.id,
          effective_from: ~D[2026-12-01]
        })

      # Check-in 23.05 pada 14 Des -> tepat waktu, tanggal 14 Des.
      assert {:ok, attendance} =
               Attendance.check_in(employee, %{
                 gps_lat: -7.75,
                 gps_lng: 110.37,
                 selfie: selfie_fixture(),
                 now: jakarta_utc(~D[2026-12-14], ~T[23:05:00])
               })

      assert attendance.attendance_date == ~D[2026-12-14]
      assert attendance.status == "tepat_waktu"

      # Check-out 07.05 pada 15 Des menutup absensi yang sama.
      assert {:ok, closed} =
               Attendance.check_out(employee, %{
                 now: jakarta_utc(~D[2026-12-15], ~T[07:05:00])
               })

      assert closed.id == attendance.id
      assert closed.attendance_date == ~D[2026-12-14]
      assert closed.check_out_at == jakarta_utc(~D[2026-12-15], ~T[07:05:00])
    end

    test "shift malam check-in dini hari terlambat dan milik tanggal kemarin" do
      employee = employee_fixture()
      [_pagi, _sore, malam] = Hris.Scheduling.seed_production_shifts!()

      {:ok, _} =
        Hris.Scheduling.create_assignment(%{
          employee_id: employee.id,
          shift_id: malam.id,
          effective_from: ~D[2026-12-01]
        })

      assert {:ok, attendance} =
               Attendance.check_in(employee, %{
                 gps_lat: -7.75,
                 gps_lng: 110.37,
                 selfie: selfie_fixture(),
                 now: jakarta_utc(~D[2026-12-15], ~T[01:00:00])
               })

      assert attendance.attendance_date == ~D[2026-12-14]
      assert attendance.status == "terlambat"
    end
  end

  describe "check-out (FR-03)" do
    test "tanpa check-in ditolak; setelah check-out tidak bisa lagi" do
      %{employee: employee} = employee_with_pagi_shift()

      assert {:error, :not_checked_in} =
               Attendance.check_out(employee, %{
                 now: jakarta_utc(~D[2026-12-14], ~T[15:00:00])
               })

      _attendance = check_in_fixture(employee)

      assert {:ok, closed} =
               Attendance.check_out(employee, %{
                 now: jakarta_utc(~D[2026-12-14], ~T[16:30:00])
               })

      # Lewat jam shift tidak membuat lembur apa pun: hanya check_out_at.
      assert closed.check_out_at == jakarta_utc(~D[2026-12-14], ~T[16:30:00])

      assert {:error, :already_checked_out} =
               Attendance.check_out(employee, %{
                 now: jakarta_utc(~D[2026-12-14], ~T[17:00:00])
               })
    end
  end

  describe "koreksi absensi (FR-04, UAT-07)" do
    test "lupa check-in: ajukan, HR setujui, absensi dibuat + audit tercatat" do
      %{employee: employee} = employee_with_pagi_shift()
      hr = user_with_role_fixture("hr")

      assert {:ok, correction} =
               Attendance.submit_correction(employee, %{
                 attendance_date: ~D[2026-12-14],
                 requested_check_in_at: jakarta_utc(~D[2026-12-14], ~T[07:08:00]),
                 requested_check_out_at: jakarta_utc(~D[2026-12-14], ~T[15:02:00]),
                 reason: "Lupa check-in, langsung ke lini produksi"
               })

      assert correction.status == "diajukan"
      assert [pending] = Attendance.list_pending_corrections()
      assert pending.id == correction.id

      assert {:ok, approved} = Attendance.approve_correction(correction, hr)
      assert approved.status == "disetujui"
      assert approved.reviewed_by_id == hr.id
      assert approved.reviewed_at != nil
      assert approved.previous_check_in_at == nil

      attendance = Attendance.get_attendance_for(employee.id, ~D[2026-12-14])
      assert attendance.check_in_at == jakarta_utc(~D[2026-12-14], ~T[07:08:00])
      assert attendance.check_out_at == jakarta_utc(~D[2026-12-14], ~T[15:02:00])
      # Status telat dihitung ulang dari jam shift: 07.08 tepat waktu.
      assert attendance.status == "tepat_waktu"
      assert attendance.corrected_by_id == hr.id
      assert attendance.corrected_at != nil
      assert Attendance.list_pending_corrections() == []

      # Sudah diproses tidak bisa diproses lagi.
      assert {:error, :already_reviewed} = Attendance.approve_correction(approved, hr)
    end

    test "koreksi atas absensi ada: nilai lama tersimpan sebagai snapshot audit" do
      %{employee: employee} = employee_with_pagi_shift()
      hr = user_with_role_fixture("hr")
      original = check_in_fixture(employee)

      {:ok, correction} =
        Attendance.submit_correction(employee, %{
          attendance_date: ~D[2026-12-14],
          requested_check_in_at: jakarta_utc(~D[2026-12-14], ~T[06:58:00]),
          requested_check_out_at: jakarta_utc(~D[2026-12-14], ~T[15:00:00]),
          reason: "Jam check-in tercatat terlambat karena antre"
        })

      assert correction.attendance_id == original.id
      assert {:ok, approved} = Attendance.approve_correction(correction, hr)
      assert approved.previous_check_in_at == original.check_in_at

      attendance = Attendance.get_attendance_for(employee.id, ~D[2026-12-14])
      assert attendance.id == original.id
      assert attendance.check_in_at == jakarta_utc(~D[2026-12-14], ~T[06:58:00])
      # Selfie asli tetap ada.
      assert attendance.selfie_key == original.selfie_key
    end

    test "HR menolak wajib alasan; absensi tidak berubah" do
      %{employee: employee} = employee_with_pagi_shift()
      hr = user_with_role_fixture("hr")

      {:ok, correction} =
        Attendance.submit_correction(employee, %{
          attendance_date: ~D[2026-12-14],
          requested_check_in_at: jakarta_utc(~D[2026-12-14], ~T[07:00:00]),
          reason: "Lupa"
        })

      assert {:error, :review_note_required} =
               Attendance.reject_correction(correction, hr, "  ")

      assert {:ok, rejected} =
               Attendance.reject_correction(correction, hr, "Tidak ada bukti pendukung")

      assert rejected.status == "ditolak"
      assert rejected.review_note == "Tidak ada bukti pendukung"
      assert rejected.reviewed_by_id == hr.id
      assert Attendance.get_attendance_for(employee.id, ~D[2026-12-14]) == nil
    end

    test "pengajuan ganda yang menunggu untuk tanggal sama ditolak" do
      %{employee: employee} = employee_with_pagi_shift()

      attrs = %{
        attendance_date: ~D[2026-12-14],
        requested_check_in_at: jakarta_utc(~D[2026-12-14], ~T[07:00:00]),
        reason: "Lupa check-in"
      }

      assert {:ok, _} = Attendance.submit_correction(employee, attrs)
      assert {:error, %Ecto.Changeset{}} = Attendance.submit_correction(employee, attrs)
    end
  end

  describe "storage selfie" do
    test "adapter lokal simpan/ambil/hapus; kunci traversal ditolak" do
      key = Storage.selfie_key(123, ~D[2026-12-14], "image/png")
      assert :ok = Storage.put(key, "isi-foto", "image/png")
      assert {:ok, "isi-foto", "image/png"} = Storage.fetch(key)
      assert :ok = Storage.delete(key)
      assert {:error, :not_found} = Storage.fetch(key)
      assert {:error, :invalid_key} = Storage.put("../jahat.png", "x", "image/png")
    end

    test "adapter S3 tanpa konfigurasi gagal jelas, tidak fallback lokal" do
      previous = Application.get_env(:hris, :selfie_storage)
      Application.put_env(:hris, :selfie_storage, adapter: Hris.Attendance.Storage.S3)
      on_exit(fn -> Application.put_env(:hris, :selfie_storage, previous) end)

      assert {:error, :s3_not_configured} = Storage.put("selfies/x.jpg", "x", "image/jpeg")
      assert {:error, :s3_not_configured} = Storage.fetch("selfies/x.jpg")
    end

    test "haversine masuk akal" do
      # 0,01 derajat lintang ~ 1,11 km
      distance = Gps.haversine_m(-7.75, 110.37, -7.74, 110.37)
      assert distance > 1_000 and distance < 1_200
      assert Gps.haversine_m(-7.75, 110.37, -7.75, 110.37) == 0.0
    end
  end

  describe "rekap & kepemilikan" do
    test "list_for_employee hanya milik sendiri; rekap filter tanggal/status" do
      %{employee: e1} = employee_with_pagi_shift()
      %{employee: e2} = employee_with_pagi_shift()
      _a1 = check_in_fixture(e1)

      _a2 =
        check_in_fixture(e2, %{now: jakarta_utc(~D[2026-12-14], ~T[07:30:00])})

      assert [%{employee_id: id}] = Attendance.list_for_employee(e1.id)
      assert id == e1.id

      recap = Attendance.list_recap(date: ~D[2026-12-14])
      assert length(recap) == 2

      assert [%{employee_id: late_id}] =
               Attendance.list_recap(date: ~D[2026-12-14], status: "terlambat")

      assert late_id == e2.id
      assert Attendance.list_recap(date: ~D[2026-12-13]) == []
    end
  end
end
