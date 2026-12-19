defmodule Hris.StorageTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Hris.Attendance.Storage
  alias Hris.Attendance.Storage.S3

  @s3_config [
    adapter: S3,
    s3_endpoint: "https://is3.example.id",
    s3_bucket: "hris-selfie",
    s3_access_key_id: "AKIDEXAMPLE",
    s3_secret_access_key: "secret-example",
    s3_region: "id-jkt-1",
    s3_addressing_style: "path"
  ]

  setup do
    previous_storage = Application.get_env(:hris, :selfie_storage)
    previous_env = Application.get_env(:hris, :env)

    on_exit(fn ->
      Application.put_env(:hris, :selfie_storage, previous_storage)
      Application.put_env(:hris, :env, previous_env)
    end)

    :ok
  end

  defp put_config(storage, env) do
    Application.put_env(:hris, :selfie_storage, storage)
    Application.put_env(:hris, :env, env)
  end

  describe "status/0 jujur dari adapter aktif" do
    test "adapter lokal -> :local" do
      put_config([adapter: Storage.Local, local_dir: "priv/uploads/selfies"], :prod)
      assert Storage.status() == :local
    end

    test "adapter S3 lengkap -> :s3" do
      put_config(@s3_config, :prod)
      assert Storage.status() == :s3
      assert S3.configured?()
    end

    test "adapter S3 belum lengkap -> :s3_not_configured, bukan fallback lokal" do
      put_config([adapter: S3, s3_endpoint: "https://is3.example.id"], :prod)
      assert Storage.status() == :s3_not_configured
      refute S3.configured?()
      assert {:error, :s3_not_configured} = S3.put("selfies/1/x.jpg", "isi", "image/jpeg")
    end

    test "addressing style tidak dikenal -> belum terkonfigurasi" do
      put_config(Keyword.put(@s3_config, :s3_addressing_style, "aneh"), :prod)
      assert Storage.status() == :s3_not_configured
    end
  end

  describe "production_warning?/0 + log boot" do
    test "produksi + lokal -> peringatan dan log jelas" do
      put_config([adapter: Storage.Local], :prod)
      assert Storage.production_warning?()

      log = capture_log(fn -> assert Storage.warn_if_production_unsafe() == :local end)
      assert log =~ "PENYIMPANAN SELFIE/SURAT DOKTER BELUM DIKONFIGURASI"
      assert log =~ "Check-in tidak diblokir"
    end

    test "produksi + S3 lengkap -> tidak ada peringatan" do
      put_config(@s3_config, :prod)
      refute Storage.production_warning?()

      log = capture_log(fn -> assert Storage.warn_if_production_unsafe() == :s3 end)
      refute log =~ "BELUM DIKONFIGURASI"
    end

    test "dev/test + lokal -> tidak diperingatkan" do
      put_config([adapter: Storage.Local], :test)
      refute Storage.production_warning?()
    end
  end

  describe "S3 addressing style + signing" do
    defp cfg(style) do
      %{
        endpoint: "https://is3.example.id",
        bucket: "hris-selfie",
        access_key_id: "AKIDEXAMPLE",
        secret_access_key: "secret-example",
        region: "id-jkt-1",
        addressing_style: style
      }
    end

    test "path-style: {endpoint}/{bucket}/{key}" do
      target = S3.request_target(cfg("path"), "selfies/7/2026-12-19/abc.jpg")

      assert target.url == "https://is3.example.id/hris-selfie/selfies/7/2026-12-19/abc.jpg"
      assert target.host == "is3.example.id"
      assert target.path == "/hris-selfie/selfies/7/2026-12-19/abc.jpg"
    end

    test "virtual-host: {bucket}.{host}/{key}" do
      target = S3.request_target(cfg("virtual"), "selfies/7/2026-12-19/abc.jpg")

      assert target.url == "https://hris-selfie.is3.example.id/selfies/7/2026-12-19/abc.jpg"
      assert target.host == "hris-selfie.is3.example.id"
      assert target.path == "/selfies/7/2026-12-19/abc.jpg"
    end

    test "signing deterministik, host ikut ditandatangani, beda style beda signature" do
      now = ~U[2026-12-19 07:00:00Z]
      key = "selfies/7/2026-12-19/abc.jpg"

      path_req = S3.build_signed_request(cfg("path"), :put, key, "isi", "image/jpeg", now)
      virtual_req = S3.build_signed_request(cfg("virtual"), :put, key, "isi", "image/jpeg", now)
      path_again = S3.build_signed_request(cfg("path"), :put, key, "isi", "image/jpeg", now)

      assert path_req.signature == path_again.signature
      assert path_req.signature != virtual_req.signature
      assert path_req.signed_headers =~ "host"
      assert {"authorization", auth} = List.keyfind(path_req.headers, "authorization", 0)
      assert auth =~ "Credential=AKIDEXAMPLE/20261219/id-jkt-1/s3/aws4_request"
      assert auth =~ "Signature=#{path_req.signature}"
      # Header host tidak dikirim manual (Req mengisinya dari URL).
      refute List.keyfind(path_req.headers, "host", 0)
    end
  end
end
