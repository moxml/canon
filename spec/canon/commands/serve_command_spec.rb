# frozen_string_literal: true

require "spec_helper"
require "canon/commands/serve_command"
require "canon/cli"
require "net/http"
require "open3"
require "stringio"
require "timeout"

RSpec.describe Canon::Commands::ServeCommand do
  def capture_stdout
    original = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = original
  end

  describe "option validation" do
    def run_with(options)
      described_class.new(options).run
    end

    it "aborts on an out-of-range port" do
      expect { run_with(port: 70_000) }
        .to output(/Error: Invalid --port: 70000/).to_stderr
        .and raise_error(SystemExit) do |error|
          expect(error.status).to eq(1)
        end
    end

    it "aborts on a non-positive max size" do
      expect { run_with(max_size: 0) }
        .to output(/Error: Invalid --max-size: 0/).to_stderr
        .and raise_error(SystemExit) do |error|
          expect(error.status).to eq(1)
        end
    end

    it "aborts on a non-positive timeout" do
      expect { run_with(timeout: -1) }
        .to output(/Error: Invalid --timeout/).to_stderr
        .and raise_error(SystemExit) do |error|
          expect(error.status).to eq(1)
        end
    end
  end

  describe "CLI wiring" do
    it "is listed in the CLI help with its options" do
      output = capture_stdout { Canon::Cli.start(["help", "serve"]) }
      expect(output).to include("Start a minimal, stdlib-only HTTP/1.1 service")
      expect(output).to include("--host=HOST")
      expect(output).to include("--port=N")
      expect(output).to include("--max-size=N")
      expect(output).to include("--timeout=N")
      expect(output).to include("/v1/canonicalize")
    end
  end

  describe "running the process" do
    let(:exe) { File.expand_path("../../../exe/canon", __dir__) }

    it "binds an ephemeral port, prints it, serves and exits 0 on SIGTERM" do
      skip "POSIX SIGTERM handling" if Gem.win_platform?
      wait_thread = nil
      stdin = nil

      Open3.popen3(RbConfig.ruby, exe, "serve", "--port", "0",
                   "--timeout", "10") do |i, o, _e, wait|
        stdin = i
        stdout = o
        wait_thread = wait
        stdin.close

        line = Timeout.timeout(60) { stdout.gets }
        expect(line).to match(
          %r{\ACanon server listening on http://127\.0\.0\.1:(\d+)\n\z},
        )
        port = line[/:(\d+)\n\z/, 1].to_i
        expect(port).to be > 0

        response = Net::HTTP.start("127.0.0.1", port, nil,
                                   open_timeout: 5, read_timeout: 10) do |http|
          http.get("/health")
        end
        expect(response.code).to eq("200")
        expect(Canon::JsonParsing.parse(response.body)["status"]).to eq("ok")

        Process.kill("TERM", wait.pid)
        status = Timeout.timeout(30) { wait.value }
        expect(status.exitstatus).to eq(0)
      ensure
        if wait_thread&.alive?
          Process.kill("KILL", wait_thread.pid)
          wait_thread.join(5)
        end
        stdin&.close unless stdin&.closed?
      end
    end
  end
end
