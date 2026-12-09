import csv
import json
import re
from collections import Counter, defaultdict
from pathlib import Path


ROOT = Path(r"C:\APPS\EssilorLuxottica Support Tools")
OUTPUT_ROOT = ROOT / "PrinterManagement"
DATA_DIR = OUTPUT_ROOT / "Data"

PRINTER_CSV = DATA_DIR / "PrinterCatalog.csv"
DRIVER_ROOT = ROOT / "CorePackages" / "Printer Drivers"

CATALOG_COLUMNS = ["PRINTER", "LOCATION", "IP", "BRAND", "MODEL", "STATUS"]
DRIVER_EXTENSIONS = {".inf", ".cat", ".cab", ".exe", ".msi", ".ppd", ".gpd"}

EXCLUDED_OPERATIONAL_MODELS = {
    ("zebra", "zxp series 7"),
}

MODEL_EQUIVALENTS = {
    ("hp", "laserjet e60175"): ["e60155 e60175", "e60155 e60165 e60175", "hp laserjet e60175"],
    ("hp", "laserjet mfp e62655"): ["e62655 e62675", "hp laserjet mfp e62655"],
    ("hp", "laserjet 600 m603"): ["m601 m602 m603", "laserjet 600 m603", "m603"],
    ("lexmark", "mx417de"): ["mx410 series", "mx410 series xl", "mx417", "mx417de"],
}

FAMILY_REVIEW_HINTS = {
    ("lexmark", "mx417de"): "Family candidate only. INF declares Lexmark MX410 Series XL; test manually before production use.",
}

SPECIAL_MODEL_MATCHES = {
    ("lexmark", "ms811"): {
        "status": "PROBABLE_FAMILY",
        "driver_terms": ["lmadpp40.inf", "lexmark ms810 series xl", "ms810 series xl"],
        "note": "Candidate family match. INF points to Lexmark MS810 Series XL; confirm before production use.",
    },
    ("lexmark", "xm3150"): {
        "status": "REVIEW_REQUIRED",
        "driver_terms": ["lmud1p40.inf", "lexmark universal v2 xl", "universal v2 xl"],
        "note": "Review required. INF points to Lexmark Universal v2 XL; verify against the device model.",
    },
    ("hp", "color laserjet x55745"): {
        "status": "REVIEW_REQUIRED",
        "driver_terms": ["hponeDriver.3081_v3_x64.inf".lower(), "hp smart universal printing (v3)", "smart universal printing (v3)"],
        "note": "Review required. Candidate is HP Smart Universal Printing (V3) (v3.08.1).",
    },
    ("hp", "laserjet 4250"): {
        "status": "REVIEW_REQUIRED",
        "driver_terms": ["hpcu180t.inf", "hp universal printing pcl 5", "universal printing pcl 5"],
        "note": "Review required. Candidate is HP Universal Printing PCL 5.",
    },
    ("hp", "officejet pro 8600"): {
        "status": "REVIEW_REQUIRED",
        "driver_terms": ["hpvyt13.inf", "hp officejet pro 8610"],
        "note": "Keep the model-specific HP Officejet Pro 8610 driver. HP Universal PCL 6 produced corrupt output; successful printing with the model-specific package was previously validated.",
    },
    ("xerox", "c230"): {
        "status": "REVIEW_REQUIRED",
        "driver_terms": ["x3univx.inf", "xerox global print driver", "xerox global print driver pcl6"],
        "note": "Using Xerox Global Print Driver PCL6 x64 as fallback for Xerox C230. Test before approving broadly.",
    },
}

XEROX_GPD_MODELS = {
    ("xerox", "phaser 6510"),
    ("xerox", "phaser 6510dn"),
    ("xerox", "phaser 6600n"),
    ("xerox", "versalink b600"),
    ("xerox", "versalink b605"),
    ("xerox", "workcentre 5335"),
    ("xerox", "workcentre 6515"),
    ("xerox", "workcentre 6515dn mfp"),
}

HP_UPD_FALLBACK_MODELS = {
    ("hp", "color laserjet cm2320n"),
    ("hp", "color laserjet x55745"),
    ("hp", "laserjet e50145"),
    ("hp", "laserjet e60155"),
    ("hp", "laserjet e60165"),
    ("hp", "laserjet e60175"),
    ("hp", "laserjet m406"),
    ("hp", "laserjet m605"),
    ("hp", "laserjet m608"),
    ("hp", "laserjet mfp e62655"),
    ("hp", "laserjet mfp m426"),
    ("hp", "laserjet mfp x62757"),
    ("hp", "laserjet p2055dn"),
    ("hp", "laserjet pro m404"),
    ("hp", "laserjet pro mfp m26nw"),
    ("hp", "laserjet e4004dn"),
}

DRIVER_APPROVAL_OVERRIDES = {
    ("hp", "laserjet e4004dn"): {
        "Approval": "Approved",
        "PackageFolder": "upd-pcl6-win10-x64-8.2.0.26778",
        "InfPath": "upd-pcl6-win10-x64-8.2.0.26778\\hpcu360u.inf",
        "DriverVersion": "61.360.01.26778",
    },
}

SPECIAL_FALLBACK_MATCHES = {
    ("brother", "mfc 7360n"): {
        "status": "REVIEW_REQUIRED",
        "driver_terms": ["brother mfc 7360n", "brpom10a.inf", "brprmb0a.inf"],
        "note": "Review required. Existing Brother package found, but no primary NTamd64 Printer INF was validated.",
    },
    ("canon", "ir adv 6855"): {
        "status": "REVIEW_REQUIRED",
        "driver_terms": ["canon generic plus pcl6", "cnp60ma64.inf", "canon ir adv 6855"],
        "note": "Review required. Candidate package found with Canon Generic Plus PCL6 x64 evidence; verify against the device model.",
    },
    ("lexmark", "xm7370"): {
        "status": "REVIEW_REQUIRED",
        "driver_terms": ["lexmark xm7370", "lmu03p40.inf"],
        "note": "Review required. Existing Lexmark XM7370 package found, but no primary NTamd64 Printer INF was validated.",
    },
    **{
        key: {
            "status": "REVIEW_REQUIRED",
            "driver_terms": ["x3univx.inf", "xerox global print driver", "xerox global print driver pcl6"],
            "note": "Using Xerox Global Print Driver PCL6 x64. Test one Xerox printer before approving broadly.",
        }
        for key in XEROX_GPD_MODELS
    },
    **{
        key: {
            "status": "REVIEW_REQUIRED",
            "driver_terms": ["hpcu360u.inf", "hp universal printing pcl 6", "hp universal printing pcl 6 v8 2 0"],
            "note": (
                "HP Universal Print Driver PCL 6 has a user-confirmed successful print test on this model."
                if key == ("hp", "laserjet e4004dn")
                else "Using HP Universal Print Driver PCL6 x64 as fallback. Test before approving broadly."
            ),
        }
        for key in HP_UPD_FALLBACK_MODELS
    },
}


def clean(value):
    if value is None:
        return ""
    return str(value).strip()


def normalize_status(value):
    text = clean(value)
    if text.lower() == "off":
        return "Off"
    if text.lower() == "working":
        return "Working"
    if text.lower() == "recycled":
        return "Recycled"
    return text


def norm(value):
    return re.sub(r"[^a-z0-9]+", " ", clean(value).lower()).strip()


def compact(value):
    return re.sub(r"[^a-z0-9]+", "", clean(value).lower())


def is_excluded_operational_model(brand, model):
    return (norm(brand), norm(model)) in EXCLUDED_OPERATIONAL_MODELS


def natural_key(value):
    text = clean(value).lower()
    parts = re.split(r"(\d+)", text)
    key = []
    for part in parts:
        if part.isdigit():
            key.append(int(part))
        else:
            key.append(part)
    return key


def printer_sort_key(row):
    printer = clean(row.get("PRINTER", ""))
    printer_upper = printer.upper()
    carp_match = re.fullmatch(r"CARP(\d+)", printer_upper)
    if carp_match:
        return (0, int(carp_match.group(1)), natural_key(printer_upper))
    return (1, natural_key(printer_upper))


def rel(path):
    return str(path.relative_to(DRIVER_ROOT)).replace("/", "\\")


def package_folder(path):
    relative = path.relative_to(DRIVER_ROOT)
    return relative.parts[0] if len(relative.parts) > 1 else ""


def read_text(path):
    data = path.read_bytes()
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        try:
            return data.decode("utf-16")
        except UnicodeDecodeError:
            pass
    for encoding in ("utf-8-sig", "cp1252", "latin-1"):
        try:
            return data.decode(encoding)
        except UnicodeDecodeError:
            continue
    return data.decode("latin-1", errors="replace")


def parse_inf(path):
    text = read_text(path)
    sections = defaultdict(list)
    current = None
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith(";"):
            continue
        section_match = re.match(r"^\[(.+?)\]$", line)
        if section_match:
            current = section_match.group(1).strip()
            continue
        if current:
            sections[current].append(line)

    strings = {}
    for section_name, lines in sections.items():
        if section_name.lower().startswith("strings"):
            for line in lines:
                if "=" not in line:
                    continue
                key, value = line.split("=", 1)
                strings[key.strip().strip("%").lower()] = value.strip().strip('"')

    def resolve(value):
        value = clean(value)

        def repl(match):
            key = match.group(1).lower()
            return strings.get(key, match.group(0))

        value = re.sub(r"%([^%]+)%", repl, value)
        return value.strip().strip('"')

    version = {}
    for line in sections.get("Version", []):
        if "=" in line:
            key, value = line.split("=", 1)
            version[key.strip().lower()] = resolve(value.split(";", 1)[0].strip())

    architectures = set()
    candidate_sections = []
    for section_name in sections:
        section_lower = section_name.lower()
        if "ntamd64" in section_lower:
            architectures.add("NTamd64")
            candidate_sections.append(section_name)
        if "ntarm64" in section_lower:
            architectures.add("NTarm64")
        if "ntx86" in section_lower or section_lower.endswith(".nt"):
            architectures.add("NTx86")

    models = []
    skip_left = ("copyfiles", "addreg", "delreg", "include", "needs", "driverver", "catalogfile")
    for section_name, lines in sections.items():
        section_lower = section_name.lower()
        if any(token in section_lower for token in ("version", "strings", "destinationdirs", "sourcedisks", "controlflags")):
            continue
        for line in lines:
            if "=" not in line:
                continue
            left, right = line.split("=", 1)
            left = left.strip()
            right_lower = right.lower()
            if not left or left.lower().startswith(skip_left):
                continue
            if "ntamd64" not in section_lower and "ntamd64" not in right_lower:
                continue
            if "," not in right:
                continue
            model = resolve(left)
            if model and len(model) > 2 and not model.lower().startswith(skip_left):
                models.append(model)

    seen = set()
    unique_models = []
    for model in models:
        key = norm(model)
        if key and key not in seen:
            seen.add(key)
            unique_models.append(model)

    catalog_file = version.get("catalogfile", "")
    if not catalog_file:
        for key, value in version.items():
            if key.startswith("catalogfile"):
                catalog_file = value
                break

    candidate_driver_name = ""
    for model in unique_models:
        if any(ch.isdigit() for ch in model) and len(norm(model).split()) > 1:
            candidate_driver_name = model
            break
    ricoh_name = next((model for model in unique_models if model.upper().startswith("RICOH ")), "")
    if ricoh_name:
        candidate_driver_name = ricoh_name
    elif not candidate_driver_name and unique_models:
        candidate_driver_name = unique_models[0]
    return {
        "Provider": version.get("provider", ""),
        "DriverClass": version.get("class", ""),
        "ClassGuid": version.get("classguid", ""),
        "DriverDate": version.get("driverver", "").split(",", 1)[0].strip(),
        "DriverVersion": version.get("driverver", "").split(",", 1)[1].strip() if "," in version.get("driverver", "") else "",
        "Architecture": "; ".join(sorted(architectures)) or "Unknown",
        "CatalogFile": catalog_file,
        "DetectedModels": " | ".join(unique_models),
        "CandidateDriverName": candidate_driver_name,
    }


def parse_ppd(path):
    text = read_text(path)
    models = []
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("*%") or line.startswith("%"):
            continue
        if not line.startswith("*"):
            continue
        if ":" not in line:
            continue
        key, value = line.split(":", 1)
        key = key.strip().lower()
        if key not in {"*modelname", "*nickname", "*product", "*shortnickname"}:
            continue
        value = clean(value).strip().strip('"').strip("'")
        value = value.strip("()")
        if value:
            models.append(value)

    seen = set()
    unique_models = []
    for model in models:
        key = norm(model)
        if key and key not in seen:
            seen.add(key)
            unique_models.append(model)
    return {
        "DetectedPpdModels": " | ".join(unique_models),
        "CandidateDriverName": unique_models[0] if unique_models else "",
    }


def classify_inf_candidate(path, row):
    reasons = []
    relative_lower = rel(path).lower()
    name_lower = path.name.lower()
    driver_class = row.get("DriverClass", "").lower()
    architecture = row.get("Architecture", "")

    if name_lower in {"autorun.inf", "ntprint.inf"}:
        reasons.append("Excluded INF file name")
    if "stub" in name_lower:
        reasons.append("Stub INF")
    if driver_class != "printer":
        reasons.append(f"Class is {row.get('DriverClass') or 'blank'}, not Printer")
    if driver_class in {"usb", "dot4", "dot4print", "ports"}:
        reasons.append(f"Auxiliary class {row.get('DriverClass')}")
    if "\\fax\\" in relative_lower or "/fax/" in relative_lower or " fax" in relative_lower:
        reasons.append("Located in Fax path")
    if "\\scan\\" in relative_lower or "/scan/" in relative_lower or " scan" in relative_lower:
        reasons.append("Located in Scan path")
    if "NTamd64" not in architecture:
        reasons.append("No NTamd64 architecture")
    if not row.get("DetectedModels"):
        reasons.append("No printer models detected")

    return not reasons, "; ".join(reasons)


def load_printer_catalog():
    with PRINTER_CSV.open("r", newline="", encoding="utf-8-sig") as handle:
        reader = csv.DictReader(handle)
        missing_columns = [column for column in CATALOG_COLUMNS if column not in (reader.fieldnames or [])]
        if missing_columns:
            raise ValueError(f"Printer catalog is missing required columns: {', '.join(missing_columns)}")
        rows = []
        for source in reader:
            item = {column: clean(source.get(column, "")) for column in CATALOG_COLUMNS}
            if not any(item.values()):
                continue
            item["STATUS"] = normalize_status(item["STATUS"])
            rows.append(item)
    rows.sort(key=printer_sort_key)
    return rows


def load_operational_printers(printers):
    return [
        p for p in printers
        if p["STATUS"].lower() in {"working", "off"} and not is_excluded_operational_model(p["BRAND"], p["MODEL"])
    ]


def write_csv(path, rows, columns):
    with path.open("w", newline="", encoding="utf-8-sig") as handle:
        writer = csv.DictWriter(handle, fieldnames=columns)
        writer.writeheader()
        for row in rows:
            writer.writerow({column: row.get(column, "") for column in columns})


def inventory_drivers():
    files = [p for p in DRIVER_ROOT.rglob("*") if p.is_file() and p.suffix.lower() in DRIVER_EXTENSIONS]
    installers_by_package = defaultdict(list)
    for path in files:
        if path.suffix.lower() in {".exe", ".msi"}:
            installers_by_package[package_folder(path)].append(rel(path))

    rows = []
    for path in sorted(files, key=lambda p: rel(p).lower()):
        suffix = path.suffix.lower()
        folder = package_folder(path)
        row = {
            "PackageFolder": folder,
            "RelativeInfPath": rel(path),
            "InfFile": path.name,
            "Provider": "",
            "DriverClass": "",
            "ClassGuid": "",
            "DriverDate": "",
            "DriverVersion": "",
            "Architecture": "",
            "CatalogFile": "",
            "DetectedModels": "",
            "InstallerFiles": " | ".join(sorted(installers_by_package.get(folder, []))),
            "SignatureStatus": "Unknown",
            "IsPrimaryPrintDriver": "False",
            "ExclusionReason": "Support/installer file only" if suffix != ".inf" else "",
            "CandidateDriverName": "",
            "Notes": "",
            "DetectedPpdModels": "",
        }
        if suffix == ".inf":
            try:
                row.update(parse_inf(path))
                is_primary, exclusion_reason = classify_inf_candidate(path, row)
                row["IsPrimaryPrintDriver"] = "True" if is_primary else "False"
                row["ExclusionReason"] = "" if is_primary else exclusion_reason
                cat = row["CatalogFile"]
                if cat:
                    cat_path = path.parent / cat
                    row["SignatureStatus"] = "CatalogPresent" if cat_path.exists() else "CatalogReferencedMissing"
                else:
                    row["SignatureStatus"] = "NoCatalogReferenced"
            except Exception as exc:
                row["ExclusionReason"] = "INF parse error"
                row["Notes"] = f"INF parse error: {exc}"
        elif suffix == ".ppd":
            try:
                row.update(parse_ppd(path))
                row["Notes"] = f"PPD metadata only ({path.name}); treated as supporting evidence."
            except Exception as exc:
                row["Notes"] = f"PPD parse error: {exc}"
        else:
            row["Notes"] = f"Installer/support file only ({suffix}); not executed or extracted."
        rows.append(row)
    return rows


def model_terms(brand, model):
    brand_n = norm(brand)
    model_n = norm(model)
    terms = [model_n]
    terms.extend(MODEL_EQUIVALENTS.get((brand_n, model_n), []))
    tokens = [token for token in model_n.split() if any(ch.isdigit() for ch in token) and len(token) >= 3]
    terms.extend(tokens)
    return [term for term in dict.fromkeys(norm(term) for term in terms) if term]


def score_driver_match(brand, model, driver):
    brand_n = norm(brand)
    brand_c = compact(brand)
    model_n = norm(model)
    driver_name = driver.get("CandidateDriverName", "")
    detected_models = driver.get("DetectedModels", "")
    evidence_text = " ".join([
        norm(driver.get("Provider", "")),
        norm(driver_name),
        norm(detected_models),
        norm(driver.get("DetectedPpdModels", "")),
    ])
    evidence_c = compact(evidence_text)
    notes = []
    score = 0

    if brand_c and brand_c in evidence_c:
        score += 20
        notes.append("brand found in provider/model")

    exact_terms = model_terms(brand, model)
    for term in exact_terms:
        if compact(term) and compact(term) in evidence_c:
            score += 70 if term == model_n else 55
            notes.append(f"model/family term found: {term}")
            break

    if "universal" in evidence_text and brand_c and brand_c in evidence_c:
        score += 10
        notes.append("brand universal print driver")

    if FAMILY_REVIEW_HINTS.get((brand_n, model_n)):
        score = min(score, 85)
        notes.append(FAMILY_REVIEW_HINTS[(brand_n, model_n)])

    return min(score, 100), "; ".join(notes)


def special_model_match(brand, model, driver_rows, rules=None, primary_only=False):
    key = (norm(brand), norm(model))
    rule = (rules or SPECIAL_MODEL_MATCHES).get(key)
    if not rule:
        return None

    driver_terms = [norm(term) for term in rule.get("driver_terms", []) if norm(term)]
    matches = []
    for driver in driver_rows:
        if primary_only and driver.get("IsPrimaryPrintDriver") != "True":
            continue
        evidence = norm(" ".join([
            clean(driver.get("PackageFolder", "")),
            clean(driver.get("CandidateDriverName", "")),
            clean(driver.get("RelativeInfPath", "")),
            clean(driver.get("DetectedModels", "")),
            clean(driver.get("DetectedPpdModels", "")),
            clean(driver.get("Provider", "")),
            clean(driver.get("Notes", "")),
        ]))
        if any(term in evidence for term in driver_terms):
            relative = driver.get("RelativeInfPath", "").lower()
            rank = (
                0 if driver.get("IsPrimaryPrintDriver") == "True" else 1,
                0 if relative.endswith(".inf") else 1,
                0 if clean(driver.get("CandidateDriverName", "")) else 1,
                len(relative),
            )
            matches.append((rank, driver))
    if matches:
        matches.sort(key=lambda item: item[0])
        return {
            "status": rule["status"],
            "driver": matches[0][1],
            "note": rule["note"],
            "confidence": "Medium" if rule["status"] in {"PROBABLE_FAMILY", "REVIEW_REQUIRED"} else "Low",
        }
    return None


def special_fallback_match(brand, model, driver_rows):
    return special_model_match(brand, model, driver_rows, SPECIAL_FALLBACK_MATCHES, primary_only=False)


def dedupe_scored(scored):
    best_by_driver = {}
    for score, reason, driver in scored:
        key = compact(driver.get("CandidateDriverName", "")) or compact(driver.get("RelativeInfPath", ""))
        current = best_by_driver.get(key)
        if not current or score > current[0] or len(driver.get("RelativeInfPath", "")) < len(current[2].get("RelativeInfPath", "")):
            best_by_driver[key] = (score, reason, driver)
    return sorted(best_by_driver.values(), key=lambda x: (-x[0], x[2]["RelativeInfPath"]))


def select_match_status(scored, brand, model):
    scored = dedupe_scored(scored)
    if not scored:
        return "MISSING", "No primary NTamd64 Printer INF candidate found."

    top_score, top_reason, top_driver = scored[0]
    second_score = scored[1][0] if len(scored) > 1 else 0
    family_review = FAMILY_REVIEW_HINTS.get((norm(brand), norm(model)))

    if family_review:
        return "REVIEW_REQUIRED", top_reason
    if top_score >= 90 and top_score > second_score:
        return "MATCHED", top_reason
    if top_score >= 70 and top_score > second_score + 20:
        return "PROBABLE_FAMILY", top_reason
    if top_score >= 55:
        return "AMBIGUOUS", "Multiple or family-level candidates require review."
    return "MISSING", "No primary NTamd64 Printer INF candidate found."


def catalog_status(match_status):
    status_map = {
        "MATCHED": "CandidateMatched",
        "PROBABLE_FAMILY": "ProbableFamily",
        "AMBIGUOUS": "ReviewRequired",
        "REVIEW_REQUIRED": "ReviewRequired",
        "MISSING": "Missing",
        "USB": "USB",
        "PENDING_EXTRACTION": "PendingExtraction",
    }
    return status_map.get(match_status, "ReviewRequired")


def approval_for_status(status):
    approval_map = {
        "CandidateMatched": "Approved",
        "ProbableFamily": "TestRequired",
        "ReviewRequired": "TestRequired",
        "PendingExtraction": "PendingExtraction",
        "Missing": "Missing",
        "USB": "Missing",
    }
    return approval_map.get(status, "TestRequired")


def load_driver_approvals(path):
    approvals = {}
    if not path.exists():
        return approvals
    with path.open("r", newline="", encoding="utf-8-sig") as handle:
        for row in csv.DictReader(handle):
            key = (norm(row.get("BRAND", "")), norm(row.get("MODEL", "")))
            approval = clean(row.get("Approval", ""))
            if all(key) and approval in {"Approved", "TestRequired", "Deferred", "PendingExtraction", "Missing"}:
                approvals[key] = {
                    "Approval": approval,
                    "PackageFolder": clean(row.get("PackageFolder", "")),
                    "InfPath": clean(row.get("InfPath", "")),
                    "DriverVersion": clean(row.get("DriverVersion", "")),
                }
    return approvals


def review_approval_for_model(brand, model, item, previous_approvals):
    key = (norm(brand), norm(model))
    override = DRIVER_APPROVAL_OVERRIDES.get(key)
    if override and all(
        norm(override[field]) == norm(clean(item.get(field, "")))
        for field in ("PackageFolder", "InfPath", "DriverVersion")
    ):
        return override["Approval"]

    previous = previous_approvals.get(key)
    if previous and all(
        norm(previous[field]) == norm(clean(item.get(field, "")))
        for field in ("PackageFolder", "InfPath", "DriverVersion")
    ):
        return previous["Approval"]
    return approval_for_status(item.get("Status", "Missing"))


def install_ready_for_status(status, inf_path):
    if status in {"CandidateMatched", "ProbableFamily", "ReviewRequired"} and clean(inf_path):
        return "Yes"
    return "No"


def build_match_reports(printers, driver_rows):
    operational = load_operational_printers(printers)
    unique_models = {}
    for item in operational:
        key = f"{item['BRAND']}|{item['MODEL']}"
        unique_models.setdefault(key, item)

    primary_inf_rows = [row for row in driver_rows if row["IsPrimaryPrintDriver"] == "True"]
    report_rows = []
    catalog = {}
    for item in operational:
        connection_type = "USB" if item["IP"].strip().upper() == "USB" else "TCP/IP"
        if connection_type == "USB":
            status = "USB"
            scored = []
            notes = "Printer catalog IP is USB."
        else:
            special = special_model_match(item["BRAND"], item["MODEL"], driver_rows)
            if special:
                selected = special["driver"]
                status = special["status"]
                notes = special["note"]
                scored = [(100, notes, selected)]
                confidence = special["confidence"]
                report_rows.append({
                    "PRINTER": item["PRINTER"],
                    "LOCATION": item["LOCATION"],
                    "IP": item["IP"],
                    "BRAND": item["BRAND"],
                    "MODEL": item["MODEL"],
                    "STATUS": item["STATUS"],
                    "ConnectionType": connection_type,
                    "MatchStatus": status,
                    "CandidatePackageFolder": selected.get("PackageFolder", ""),
                    "CandidateInfPath": selected.get("RelativeInfPath", ""),
                    "CandidateDriverName": selected.get("CandidateDriverName", ""),
                    "Architecture": selected.get("Architecture", ""),
                    "DriverVersion": selected.get("DriverVersion", ""),
                    "DriverDate": selected.get("DriverDate", ""),
                    "Confidence": confidence,
                    "Notes": notes,
                })
                continue
            scored = []
            for driver in primary_inf_rows:
                score, reason = score_driver_match(item["BRAND"], item["MODEL"], driver)
                if score >= 55:
                    scored.append((score, reason, driver))
            scored = dedupe_scored(sorted(scored, key=lambda x: (-x[0], x[2]["RelativeInfPath"])))
            status, notes = select_match_status(scored, item["BRAND"], item["MODEL"])
            if status == "MISSING":
                fallback = special_fallback_match(item["BRAND"], item["MODEL"], driver_rows)
                if fallback:
                    selected = fallback["driver"]
                    status = fallback["status"]
                    notes = fallback["note"]
                    scored = [(100, notes, selected)]

        selected = scored[0][2] if scored else {}
        confidence_map = {
            "MATCHED": "High",
            "PROBABLE_FAMILY": "Medium",
            "AMBIGUOUS": "Medium",
            "REVIEW_REQUIRED": "Medium",
            "MISSING": "Low",
            "USB": "Low",
        }
        report_rows.append({
            "PRINTER": item["PRINTER"],
            "LOCATION": item["LOCATION"],
            "IP": item["IP"],
            "BRAND": item["BRAND"],
            "MODEL": item["MODEL"],
            "STATUS": item["STATUS"],
            "ConnectionType": connection_type,
            "MatchStatus": status,
            "CandidatePackageFolder": selected.get("PackageFolder", ""),
            "CandidateInfPath": selected.get("RelativeInfPath", ""),
            "CandidateDriverName": selected.get("CandidateDriverName", ""),
            "Architecture": selected.get("Architecture", ""),
            "DriverVersion": selected.get("DriverVersion", ""),
            "DriverDate": selected.get("DriverDate", ""),
            "Confidence": confidence_map.get(status, "Low"),
            "Notes": notes,
        })

    for key, item in sorted(unique_models.items(), key=lambda kv: kv[0].lower()):
        model_reports = [row for row in report_rows if row["BRAND"] == item["BRAND"] and row["MODEL"] == item["MODEL"]]
        best = model_reports[0]
        status = catalog_status(best["MatchStatus"])
        catalog[key] = {
            "PackageFolder": best["CandidatePackageFolder"],
            "InfPath": best["CandidateInfPath"],
            "DriverName": best["CandidateDriverName"],
            "Architecture": best["Architecture"],
            "DriverVersion": best["DriverVersion"],
            "DriverDate": best["DriverDate"],
            "Status": status,
            "Confidence": best["Confidence"],
            "InstallReady": install_ready_for_status(status, best["CandidateInfPath"]),
            "Notes": best["Notes"],
        }
    return report_rows, catalog


def write_driver_review(driver_catalog, path, previous_approvals):
    rows = []
    for key in sorted(driver_catalog):
        brand, model = key.split("|", 1)
        item = driver_catalog[key]
        status = item.get("Status", "Missing")
        rows.append({
            "BRAND": brand,
            "MODEL": model,
            "Status": status,
            "PackageFolder": item.get("PackageFolder", ""),
            "InfPath": item.get("InfPath", ""),
            "DriverName": item.get("DriverName", ""),
            "Architecture": item.get("Architecture", ""),
            "DriverVersion": item.get("DriverVersion", ""),
            "Approval": review_approval_for_model(brand, model, item, previous_approvals),
            "InstallReady": item.get("InstallReady", install_ready_for_status(status, item.get("InfPath", ""))),
            "Notes": item.get("Notes", ""),
        })
    write_csv(path, rows, ["BRAND", "MODEL", "Status", "PackageFolder", "InfPath", "DriverName", "Architecture", "DriverVersion", "Approval", "InstallReady", "Notes"])


def investigation_evidence_type(item):
    inf_path = clean(item.get("InfPath", ""))
    package = clean(item.get("PackageFolder", ""))
    notes = norm(item.get("Notes", ""))
    if "universal" in notes or "global print driver" in notes:
        return "UniversalDriver"
    if inf_path.lower().endswith(".inf"):
        return "ExtractedINF"
    if inf_path.lower().endswith(".ppd"):
        return "PPD"
    if ".msi" in notes or package.lower().endswith(".msi"):
        return "InstallerMSI"
    if ".exe" in notes or package.lower().endswith(".exe"):
        return "InstallerEXE"
    if ".cab" in notes or package.lower().endswith(".cab"):
        return "CAB"
    if package:
        return "FolderNameOnly"
    return "None"


def investigation_action(item):
    status = item.get("Status", "Missing")
    install_ready = item.get("InstallReady", "No")
    notes = norm(item.get("Notes", ""))
    if install_ready == "Yes" and "universal" in notes:
        return "UseUniversalDriver"
    if install_ready == "Yes":
        return "UseExistingExtractedDriver"
    if status == "PendingExtraction":
        return "ExtractInstaller"
    if status == "USB":
        return "MarkRecycledOrIgnore"
    if "installer" in notes:
        return "ExtractInstaller"
    return "DownloadDriver"


def write_missing_driver_investigation(driver_catalog, path, previous_approvals):
    rows = []
    for key in sorted(driver_catalog):
        brand, model = key.split("|", 1)
        item = driver_catalog[key]
        approval = review_approval_for_model(brand, model, item, previous_approvals)
        if approval == "Approved":
            continue

        install_ready = item.get("InstallReady", "No")
        evidence_type = investigation_evidence_type(item)
        rows.append({
            "BRAND": brand,
            "MODEL": model,
            "CurrentStatus": item.get("Status", "Missing"),
            "LikelyPackageExists": "Yes" if install_ready == "Yes" else ("Maybe" if evidence_type != "None" else "No"),
            "EvidenceType": evidence_type,
            "EvidencePath": item.get("InfPath", "") or item.get("PackageFolder", ""),
            "SuggestedAction": investigation_action(item),
            "Notes": item.get("Notes", ""),
        })
    write_csv(path, rows, ["BRAND", "MODEL", "CurrentStatus", "LikelyPackageExists", "EvidenceType", "EvidencePath", "SuggestedAction", "Notes"])


def write_printer_validation(printers, path):
    status_operational = [p for p in printers if p["STATUS"].lower() in {"working", "off"}]
    operational = load_operational_printers(printers)
    status_counts = Counter(p["STATUS"] or "(blank)" for p in printers)
    normalized_counts = Counter(normalize_status(p["STATUS"]) or "(blank)" for p in printers)
    printer_counts = Counter(p["PRINTER"] for p in printers if p["PRINTER"])
    ip_counts = Counter(p["IP"] for p in printers if p["IP"] and p["IP"].strip() not in {"-", "USB"})
    duplicated_printers = [k for k, v in printer_counts.items() if v > 1]
    duplicated_ips = [k for k, v in ip_counts.items() if v > 1]
    missing_brand_model = [p for p in printers if not p["BRAND"] or not p["MODEL"]]
    operational_without_ip = [p for p in operational if not p["IP"]]
    operational_usb = [p for p in operational if p["IP"].upper() == "USB"]
    working = [p for p in printers if p["STATUS"].lower() == "working"]
    off = [p for p in printers if p["STATUS"].lower() == "off"]
    recycled = [p for p in printers if p["STATUS"].lower() == "recycled"]
    working_models = sorted({f"{p['BRAND']}|{p['MODEL']}" for p in operational})

    lines = [
        "Printer Catalog Validation",
        "==========================",
        "",
        f"Source catalog: {PRINTER_CSV}",
        f"Total records: {len(printers)}",
        f"Operational records (Working + Off): {len(status_operational)}",
        f"Excluded Recycled records: {len(recycled)}",
        "",
        "Raw status counts:",
    ]
    for key, value in sorted(status_counts.items()):
        lines.append(f"- {key}: {value}")
    lines.extend([
        "",
        "Normalized status counts:",
    ])
    for key, value in sorted(normalized_counts.items()):
        lines.append(f"- {key}: {value}")
    lines.extend([
        "",
        f"Working printers: {len(working)}",
        f"Off printers: {len(off)}",
        f"Recycled printers: {len(recycled)}",
        f"Operational printers without IP: {len(operational_without_ip)}",
        f"Operational printers with IP = USB: {len(operational_usb)}",
        f"Duplicated PRINTER IDs: {len(duplicated_printers)}",
        f"Duplicated IPs, excluding placeholders: {len(duplicated_ips)}",
        f"Records without BRAND or MODEL: {len(missing_brand_model)}",
        f"Unique BRAND + MODEL combinations among Working + Off printers: {len(working_models)}",
        "",
        "Operational printers without IP:",
    ])
    lines.extend([f"- {p['PRINTER']} | {p['LOCATION']} | {p['BRAND']} {p['MODEL']}" for p in operational_without_ip] or ["- None"])
    lines.append("")
    lines.append("Operational printers with IP = USB:")
    lines.extend([f"- {p['PRINTER']} | {p['LOCATION']} | {p['BRAND']} {p['MODEL']}" for p in operational_usb] or ["- None"])
    lines.append("")
    lines.append("Duplicated PRINTER IDs:")
    lines.extend([f"- {item}: {printer_counts[item]}" for item in duplicated_printers] or ["- None"])
    lines.append("")
    lines.append("Duplicated IPs:")
    lines.extend([f"- {item}: {ip_counts[item]}" for item in duplicated_ips] or ["- None"])
    lines.append("")
    lines.append("Records without BRAND or MODEL:")
    lines.extend([f"- {p['PRINTER']} | {p['LOCATION']} | BRAND='{p['BRAND']}' | MODEL='{p['MODEL']}'" for p in missing_brand_model] or ["- None"])
    lines.append("")
    lines.append("Unique Operational BRAND + MODEL combinations:")
    lines.extend([f"- {item}" for item in working_models])
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def write_match_summary(printers, driver_rows, report_rows, driver_catalog, path, previous_approvals):
    operational = load_operational_printers(printers)
    unique_models = sorted({f"{p['BRAND']}|{p['MODEL']}" for p in operational})
    model_status = {}
    for model_key in unique_models:
        brand, model = model_key.split("|", 1)
        statuses = {r["MatchStatus"] for r in report_rows if r["BRAND"] == brand and r["MODEL"] == model}
        for preferred in ("MATCHED", "PROBABLE_FAMILY", "REVIEW_REQUIRED", "AMBIGUOUS", "USB"):
            if preferred in statuses:
                model_status[model_key] = preferred
                break
        else:
            model_status[model_key] = "MISSING"

    counts = Counter(model_status.values())
    primary_inf = [r for r in driver_rows if r["IsPrimaryPrintDriver"] == "True"]
    excluded_inf = [r for r in driver_rows if r["RelativeInfPath"].lower().endswith(".inf") and r["IsPrimaryPrintDriver"] != "True"]

    found_models = [k for k, v in model_status.items() if v == "MATCHED"]
    probable_family = [k for k, v in model_status.items() if v == "PROBABLE_FAMILY"]
    missing_models = [k for k, v in model_status.items() if v == "MISSING"]
    manual_models = []
    for model_key, status in model_status.items():
        if status not in {"AMBIGUOUS", "REVIEW_REQUIRED"}:
            continue
        brand, model = model_key.split("|", 1)
        if review_approval_for_model(brand, model, driver_catalog[model_key], previous_approvals) != "Approved":
            manual_models.append(model_key)
    usb_models = [k for k, v in model_status.items() if v == "USB"]
    approval_counts = Counter()
    for key, item in driver_catalog.items():
        brand, model = key.split("|", 1)
        approval_counts[review_approval_for_model(brand, model, item, previous_approvals)] += 1
    install_ready_counts = Counter(item.get("InstallReady", "No") for item in driver_catalog.values())

    lines = [
        "Driver Match Summary",
        "====================",
        "",
        f"Driver source folder: {DRIVER_ROOT}",
        f"Unique Operational models: {len(unique_models)}",
        f"Primary x64 Printer INF candidates: {len(primary_inf)}",
        f"Excluded INF files: {len(excluded_inf)}",
        f"MATCHED models: {counts['MATCHED']}",
        f"PROBABLE_FAMILY models: {counts['PROBABLE_FAMILY']}",
        f"AMBIGUOUS models: {counts['AMBIGUOUS']}",
        f"REVIEW_REQUIRED models: {counts['REVIEW_REQUIRED']}",
        f"MISSING models: {counts['MISSING']}",
        f"USB models: {counts['USB']}",
        "",
        "Driver review approval counts:",
        f"- Approved: {approval_counts['Approved']}",
        f"- TestRequired: {approval_counts['TestRequired']}",
        f"- Deferred: {approval_counts['Deferred']}",
        f"- PendingExtraction: {approval_counts['PendingExtraction']}",
        f"- Missing: {approval_counts['Missing']}",
        "",
        "InstallReady counts:",
        f"- Yes: {install_ready_counts['Yes']}",
        f"- No: {install_ready_counts['No']}",
        "",
        "Models found in primary x64 Printer INF:",
    ]
    lines.extend([f"- {m}" for m in found_models] or ["- None"])
    lines.append("")
    lines.append("Models probably covered by a driver family:")
    lines.extend([f"- {m}" for m in probable_family] or ["- None"])
    lines.append("")
    lines.append("Models that still have no package:")
    lines.extend([f"- {m}" for m in missing_models] or ["- None"])
    lines.append("")
    lines.append("Models that require manual testing/review:")
    lines.extend([f"- {m}: {model_status[m]}" for m in manual_models] or ["- None"])
    lines.append("")
    lines.append("USB models:")
    lines.extend([f"- {m}" for m in usb_models] or ["- None"])
    lines.append("")
    lines.append("Top exclusion reasons:")
    reason_counts = Counter()
    for row in excluded_inf:
        for reason in row["ExclusionReason"].split("; "):
            if reason:
                reason_counts[reason] += 1
    lines.extend([f"- {reason}: {count}" for reason, count in reason_counts.most_common(20)] or ["- None"])
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main():
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    (OUTPUT_ROOT / "Drivers").mkdir(parents=True, exist_ok=True)
    (OUTPUT_ROOT / "Drivers" / "README_Source.txt").write_text(
        f"Driver source folder used for inventory:\n{DRIVER_ROOT}\n\nNo driver files were copied into this folder.\n",
        encoding="utf-8",
    )

    previous_approvals = load_driver_approvals(DATA_DIR / "DriverCatalog.review.csv")
    printers = load_printer_catalog()
    operational_printers = load_operational_printers(printers)
    write_csv(DATA_DIR / "PrinterCatalog.csv", printers, CATALOG_COLUMNS)
    write_printer_validation(printers, DATA_DIR / "PrinterCatalog_Validation.txt")

    driver_rows = inventory_drivers()
    driver_columns = [
        "PackageFolder", "RelativeInfPath", "InfFile", "Provider", "DriverClass",
        "ClassGuid", "DriverDate", "DriverVersion", "Architecture", "CatalogFile",
        "DetectedModels", "DetectedPpdModels", "InstallerFiles", "SignatureStatus", "IsPrimaryPrintDriver",
        "ExclusionReason", "CandidateDriverName", "Notes",
    ]
    write_csv(DATA_DIR / "DriverInventory.csv", driver_rows, driver_columns)

    report_rows, driver_catalog = build_match_reports(printers, driver_rows)
    report_columns = [
        "PRINTER", "LOCATION", "IP", "BRAND", "MODEL", "STATUS", "ConnectionType",
        "MatchStatus", "CandidatePackageFolder", "CandidateInfPath",
        "CandidateDriverName", "Architecture", "DriverVersion", "DriverDate",
        "Confidence", "Notes",
    ]
    write_csv(DATA_DIR / "DriverMatchReport.csv", report_rows, report_columns)
    write_match_summary(printers, driver_rows, report_rows, driver_catalog, DATA_DIR / "DriverMatchSummary.txt", previous_approvals)
    (DATA_DIR / "DriverCatalog.draft.json").write_text(
        json.dumps(driver_catalog, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    write_driver_review(driver_catalog, DATA_DIR / "DriverCatalog.review.csv", previous_approvals)
    write_missing_driver_investigation(driver_catalog, DATA_DIR / "MissingDriverInvestigation.csv", previous_approvals)

    with (DATA_DIR / "DriverCatalog.review.csv").open(encoding="utf-8-sig", newline="") as handle:
        review_rows = list(csv.DictReader(handle))
    summary = {
        "PrinterRecords": len(printers),
        "OperationalPrinters": len(operational_printers),
        "WorkingPrinters": sum(1 for p in printers if p["STATUS"].lower() == "working"),
        "OffPrinters": sum(1 for p in printers if p["STATUS"].lower() == "off"),
        "RecycledPrinters": sum(1 for p in printers if p["STATUS"].lower() == "recycled"),
        "DriverInventoryRows": len(driver_rows),
        "PrimaryPrintDrivers": sum(1 for r in driver_rows if r["IsPrimaryPrintDriver"] == "True"),
        "WorkingModels": len(driver_catalog),
        "MatchStatusCounts": dict(Counter(row["MatchStatus"] for row in report_rows)),
        "ReviewApprovalCounts": dict(Counter(row["Approval"] for row in review_rows)),
        "ReviewInstallReadyCounts": dict(Counter(row["InstallReady"] for row in review_rows)),
    }
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
