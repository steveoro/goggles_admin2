# PDF Result Processing

A significant challenge in aggregating swimming results is handling the variety of formats used in PDF reports published by different organizations. `goggles_admin2` converts these PDFs into a standardized source file for Data-Fix in two ways.

## Extraction by word coordinates (default)

**Extract** on the PDF page of the Sources PDFs tab (`/sources/pdfs/show?path=…`) queues a `PdfExtractJob` (`pipeline` worker, priority 10). It reads the words of the PDF with their coordinates (`pdftotext -tsv`), rebuilds rows and columns from the page's own header and applies a small layout profile (`fin`, `dbmeeting`, `niagara`, `ficr` are shipped). The output is a native LT4 file, `crawler/data/results.new/<season_id>/<pdf base>-lt4.json`, with a check report (the report card of the page), ready for **Open in Data-Fix**. No `.txt` file is written, nothing is edited by hand, and no language model reads result rows. A PDF no profile matches gets **Draft a profile** (a draft, optionally improved by an LLM, then reviewed by the operator).

Reference: [result_extraction.md](result_extraction.md) (data flow, statuses, the layout profile format, validation flags, how to add a layout, rake tasks, measured results, known limits). The operator routine is in the [operator guide](../operator_guide.md).

## Legacy format scan

The text-based scan described in the rest of this page (`pdftotext -layout`, `PdfResults::FormatParser` and the YAML format definitions in `app/strategies/pdf_results/formats/`) is **legacy**. It is still available, unchanged, as the collapsed **Legacy scan** card of the PDF page (it opens by itself when the last run was a legacy scan), and it writes a layout-2 source. Do not write new format definitions for it unless the new extraction cannot read a PDF; new layouts go through a layout profile. The format syntax is in [pdf_layout_definition_guide.md](pdf_layout_definition_guide.md). A scan and an extraction of the same PDF never run together.

### 1. PDF to Text Conversion

*   **Trigger:** This step usually follows the download of a `.pdf` result file by the external crawler (into `crawler/data/pdfs/<season_id>/`). **Scan** on the PDF page of the Sources PDFs tab (`/sources/pdfs/show?path=…`) queues a `PdfScanJob` (`pipeline` worker, priority 10): its `PdfResults::ScanRunner` runs the conversion first when the `.txt` sibling is missing (the page shows the first text page once it exists).
*   **Tool:** It relies on the external command-line utility `pdftotext` (part of the Poppler suite). This utility must be installed on the server where `goggles_admin2` runs.
*   **Process:** `pdftotext -layout <input.pdf> <output.txt>` is executed (array form of `system`: no shell) to convert the PDF into a text file while attempting to preserve the original layout structure.
*   **Output:** A `.txt` file next to the input PDF (e.g., `crawler/data/pdfs/<season_id>/<date>-<name>-res.txt`). Only PDFs in `pdfs/<numeric season>/` are scanned: the parser takes the season from that folder.

### 2. Text Parsing and Format Recognition

*   **Trigger:** The same `PdfScanJob` parses the generated `.txt` file (optional format family filter, page range and verbose log, from the scan form). The outcome (checked formats, page count, last parsed page, format found, JSON path, log path) is stored in the ops DB (`Ops::Snapshot` `pdf_scan:<sha1>`, `PdfResults::ScanState`) and shown by the PDF page, which refreshes by itself while the scan runs: "parsed with <format>" or "no format matched at page N", with the format table and the parser log.
*   **Core Component:** The `PdfResults::FormatParser` class (`app/strategies/pdf_results/format_parser.rb`) is the heart of this process.
*   **Format Definitions:** The parser uses a collection of YAML files located in `app/strategies/pdf_results/formats/`. Each YAML file defines a specific known layout (or a family of related layouts) using regular expressions and contextual rules to identify key data points like:
    *   Meeting headers
    *   Event details (stroke, distance, gender, category)
    *   Individual results (rank, swimmer name, year, team, time, splits)
    *   Relay results
    *   Team rankings
*   **Process:**
    1.  The `FormatParser` reads the `.txt` file page by page.
    2.  It compares the text content against the definitions in the various format YAML files.
    3.  It identifies which format(s) best match the structure of the text on each page. A single PDF/TXT file can contain multiple different formats across its pages.

### 3. Data Extraction and Standardization

*   **Intermediate Conversion:** As different formats are recognized, the extracted data is converted into a common intermediate structure, likely involving classes like `PdfResults::L2Converter` and `PdfResults::L2EventSection`. This allows consistent handling regardless of the original PDF layout.
*   **Data Aggregation:** The parser aggregates the data extracted from all pages according to the recognized formats.
*   **Cleanup:** A blank team name is filled with the team of another row of the same swimmer (`PdfResults::ScanRunner`; no DB lookup, the Data-Fix solvers do the rest).
*   **Output:** The final result of this stage is a Ruby Hash containing the structured meeting results data.

### 4. JSON Serialization

*   **Trigger:** `PdfResults::ScanRunner` writes it at the end of a scan that recognised a format.
*   **Process:** The final Ruby Hash generated by the parser is serialized into a **standardized JSON file** (layout 2).
*   **Output:** `crawler/data/results.new/<season_id>/<pdf base>.json`, ready for the next stage: **Open in Data-Fix** on the PDF page (a full parse), or **Prepare** on the Sources Results tab (a non-FIN source).

This process ensures that despite the diverse and often inconsistent formatting of source PDFs, the results data is transformed into a predictable structure for reliable import into the Goggles database.
