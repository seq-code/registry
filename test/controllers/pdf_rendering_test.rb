require 'test_helper'
require 'minitest/mock'

class PdfRenderingTest < ActionDispatch::IntegrationTest
  # A WickedPdf stand-in that fails the way wicked_pdf does when wkhtmltopdf
  # exits with an error or is killed by bin/wkhtmltopdf-timeout
  class FailingWickedPdf
    def pdf_from_string(*)
      raise "Failed to execute:\n[\"wkhtmltopdf\"]\nError: PDF could not be generated!"
    end
  end

  test 'a failed name PDF render answers 503 with a short message' do
    WickedPdf.stub(:new, FailingWickedPdf.new) do
      get name_path(names(:escherichia_coli), format: :pdf)
    end

    assert_response :service_unavailable
    assert_equal '60', response.headers['Retry-After']
    assert_match(/could not be generated/, response.body)
  end

  test 'a failed register table PDF render answers 503' do
    WickedPdf.stub(:new, FailingWickedPdf.new) do
      get table_register_path(registers(:submitted), format: :pdf)
    end

    assert_response :service_unavailable
  end

  test 'the wkhtmltopdf wrapper is configured' do
    assert_equal(
      Rails.root.join('bin', 'wkhtmltopdf-timeout').to_s,
      WickedPdf.config[:exe_path]
    )
    assert File.executable?(WickedPdf.config[:exe_path])
  end
end
