# /// script
# requires-python = ">=3.10"
# dependencies = ["pyyaml==6.0.3"]
# ///
"""
Check that CITATION.cff and .zenodo.json agree on the metadata they share:
title, license, keywords (in any order) and the authors (Zenodo creators, in
order) with their ORCIDs and affiliations. Fields that only exist in one of
them (e.g. Zenodo contributors and communities) are not compared.

Also check .zenodo.json against Zenodo's deposit metadata vocabularies
(https://developers.zenodo.org/#representation), as Zenodo silently skips
archiving a release whose .zenodo.json it rejects. CITATION.cff is validated
by cffconvert.

Usage:
  uv run test/citation.py
"""

import json
import re
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent

ORCID_URL = re.compile(r"^https?://(www\.)?orcid\.org/", re.IGNORECASE)
ORCID = re.compile(r"^\d{4}-\d{4}-\d{4}-\d{3}[\dX]$")

ZENODO_FIELDS = {
    "upload_type",
    "publication_type",
    "image_type",
    "publication_date",
    "title",
    "creators",
    "description",
    "access_right",
    "license",
    "embargo_date",
    "access_conditions",
    "doi",
    "prereserve_doi",
    "keywords",
    "notes",
    "related_identifiers",
    "contributors",
    "references",
    "communities",
    "grants",
    "journal_title",
    "journal_volume",
    "journal_issue",
    "journal_pages",
    "conference_title",
    "conference_acronym",
    "conference_dates",
    "conference_place",
    "conference_url",
    "conference_session",
    "conference_session_part",
    "imprint_publisher",
    "imprint_isbn",
    "imprint_place",
    "partof_title",
    "partof_pages",
    "thesis_supervisors",
    "thesis_university",
    "subjects",
    "version",
    "language",
    "locations",
    "dates",
    "method",
}
UPLOAD_TYPES = {
    "publication",
    "poster",
    "presentation",
    "dataset",
    "image",
    "video",
    "software",
    "lesson",
    "physicalobject",
    "workflow",
    "other",
}
ACCESS_RIGHTS = {"open", "embargoed", "restricted", "closed"}
PERSON_FIELDS = {"name", "affiliation", "orcid", "gnd"}
CONTRIBUTOR_TYPES = {
    "ContactPerson",
    "DataCollector",
    "DataCurator",
    "DataManager",
    "Distributor",
    "Editor",
    "HostingInstitution",
    "Other",
    "Producer",
    "ProjectLeader",
    "ProjectManager",
    "ProjectMember",
    "RegistrationAgency",
    "RegistrationAuthority",
    "RelatedPerson",
    "ResearchGroup",
    "RightsHolder",
    "Researcher",
    "Sponsor",
    "Supervisor",
    "WorkPackageLeader",
}
RELATIONS = {
    "isCitedBy",
    "cites",
    "isSupplementTo",
    "isSupplementedBy",
    "isContinuedBy",
    "continues",
    "isDescribedBy",
    "describes",
    "hasMetadata",
    "isMetadataFor",
    "isNewVersionOf",
    "isPreviousVersionOf",
    "isPartOf",
    "hasPart",
    "isReferencedBy",
    "references",
    "isDocumentedBy",
    "documents",
    "isCompiledBy",
    "compiles",
    "isVariantFormOf",
    "isOriginalFormOf",
    "isIdenticalTo",
    "isAlternateIdentifier",
    "isReviewedBy",
    "reviews",
    "isDerivedFrom",
    "isSourceOf",
    "requires",
    "isRequiredBy",
    "isObsoletedBy",
    "obsoletes",
    "isPublishedIn",
}
RESOURCE_TYPES = UPLOAD_TYPES - {"publication", "image"} | {
    "publication-annotationcollection",
    "publication-book",
    "publication-section",
    "publication-conferencepaper",
    "publication-datamanagementplan",
    "publication-article",
    "publication-patent",
    "publication-preprint",
    "publication-deliverable",
    "publication-milestone",
    "publication-proposal",
    "publication-report",
    "publication-softwaredocumentation",
    "publication-taxonomictreatment",
    "publication-technicalnote",
    "publication-thesis",
    "publication-workingpaper",
    "publication-other",
    "image-figure",
    "image-plot",
    "image-drawing",
    "image-diagram",
    "image-photo",
    "image-other",
}
SCHEMES = {
    "ads",
    "ark",
    "arrayexpress_array",
    "arrayexpress_experiment",
    "arxiv",
    "ascl",
    "bioproject",
    "biosample",
    "doi",
    "ean13",
    "ean8",
    "ensembl",
    "genome",
    "geo",
    "gnd",
    "hal",
    "handle",
    "isbn",
    "isni",
    "issn",
    "istc",
    "lsid",
    "orcid",
    "pmcid",
    "pmid",
    "purl",
    "refseq",
    "ror",
    "sra",
    "swh",
    "uniprot",
    "url",
    "urn",
}


def orcid(value):
    return ORCID_URL.sub("", (value or "").strip()) or None


def orcid_valid(value):
    """Check the format and the ISO 7064 11,2 check digit."""
    if not ORCID.match(value):
        return False
    total = 0
    for digit in value.replace("-", "")[:-1]:
        total = (total + int(digit)) * 2
    check = (12 - total % 11) % 11
    return value[-1] == ("X" if check == 10 else str(check))


def licenses(value):
    """CFF allows one SPDX ID or a list of them, Zenodo an ID or {"id": ID}."""
    if not isinstance(value, list):
        value = [value] if value else []
    return sorted(str(v.get("id") if isinstance(v, dict) else v).lower() for v in value)


def keywords(value, file, errors):
    """Report keywords YAML doesn't read as strings (e.g. unquoted yes, 2023)."""
    for keyword in value:
        if not isinstance(keyword, str):
            errors.append(f"keyword {keyword!r} in {file} is not a string; quote it")
    return sorted(value, key=str)


def cff_person(author):
    # Same notation as `cffconvert -f zenodo`: "van Dalen Jr., Jan"
    family = " ".join(
        part
        for part in (
            author.get("name-particle"),
            author.get("family-names"),
            author.get("name-suffix"),
        )
        if part
    )
    name = ", ".join(part for part in (family, author.get("given-names")) if part)
    return {
        "name": name or author.get("name"),
        "orcid": orcid(author.get("orcid")),
        "affiliation": author.get("affiliation"),
    }


def zenodo_person(creator):
    return {
        "name": creator.get("name"),
        "orcid": orcid(creator.get("orcid")),
        "affiliation": creator.get("affiliation"),
    }


def check_enum(value, allowed, field, errors):
    if value not in allowed:
        errors.append(f"{field} {value!r} is not one of Zenodo's values")


def check_people(people, field, errors, contributors=False):
    if not isinstance(people, list):
        errors.append(f"{field} must be a list")
        return
    for i, person in enumerate(people):
        where = f"{field}[{i}]"
        if not isinstance(person, dict):
            errors.append(f"{where} must be an object")
            continue
        unknown = set(person) - PERSON_FIELDS - ({"type"} if contributors else set())
        if unknown:
            errors.append(f"{where} has unknown fields: {', '.join(sorted(unknown))}")
        if not isinstance(person.get("name"), str) or not person["name"].strip():
            errors.append(f"{where} has no name")
        if "orcid" in person and not orcid_valid(orcid(person["orcid"]) or ""):
            errors.append(f"{where} has an invalid ORCID {person['orcid']!r}")
        if contributors:
            check_enum(person.get("type"), CONTRIBUTOR_TYPES, f"{where} type", errors)


def check_zenodo(zenodo):
    errors = []
    unknown = set(zenodo) - ZENODO_FIELDS
    if unknown:
        errors.append(f"unknown fields: {', '.join(sorted(unknown))}")

    for field in ("title", "upload_type", "creators"):
        if field not in zenodo:
            errors.append(f"{field} is missing")
    check_enum(zenodo.get("upload_type"), UPLOAD_TYPES, "upload_type", errors)
    if "access_right" in zenodo:
        check_enum(zenodo["access_right"], ACCESS_RIGHTS, "access_right", errors)

    license = zenodo.get("license")
    if isinstance(license, dict):
        license = license.get("id")
    if license is not None and (
        not isinstance(license, str) or license != license.lower()
    ):
        errors.append(
            f"license {license!r} must be a lowercase Zenodo license ID, e.g. 'mit'"
        )

    check_people(zenodo.get("creators", []), "creators", errors)
    check_people(zenodo.get("contributors", []), "contributors", errors, True)

    for i, related in enumerate(zenodo.get("related_identifiers", [])):
        where = f"related_identifiers[{i}]"
        if not related.get("identifier"):
            errors.append(f"{where} has no identifier")
        check_enum(related.get("relation"), RELATIONS, f"{where} relation", errors)
        if "resource_type" in related:
            check_enum(
                related["resource_type"],
                RESOURCE_TYPES,
                f"{where} resource_type",
                errors,
            )
        if "scheme" in related:
            check_enum(related["scheme"], SCHEMES, f"{where} scheme", errors)

    for i, community in enumerate(zenodo.get("communities", [])):
        if set(community) != {"identifier"} or not community["identifier"]:
            errors.append(f'communities[{i}] must be {{"identifier": ...}}')

    language = zenodo.get("language")
    if language is not None and not re.fullmatch(r"[a-z]{3}", str(language)):
        errors.append(f"language {language!r} must be an ISO 639-2/3 code")

    if not all(isinstance(k, str) for k in zenodo.get("keywords", [])):
        errors.append("keywords must be strings")

    for field in ("version", "publication_date"):
        if field in zenodo:
            errors.append(
                f"sets {field}; leave it out so Zenodo takes it from the release"
            )
    return errors


def main():
    cff = yaml.safe_load((ROOT / "CITATION.cff").read_text(encoding="utf-8"))
    zenodo = json.loads((ROOT / ".zenodo.json").read_text(encoding="utf-8"))

    keyword_errors = []
    pairs = {
        "title": (cff.get("title"), zenodo.get("title")),
        "license": (licenses(cff.get("license")), licenses(zenodo.get("license"))),
        "keywords": (
            keywords(cff.get("keywords", []), "CITATION.cff", keyword_errors),
            keywords(zenodo.get("keywords", []), ".zenodo.json", []),
        ),
        "authors/creators": (
            [cff_person(a) for a in cff.get("authors", [])],
            [zenodo_person(c) for c in zenodo.get("creators", [])],
        ),
    }

    errors = 0
    for message in keyword_errors:
        errors += 1
        print(f"::error::{message}")

    for field, (in_cff, in_zenodo) in pairs.items():
        if in_cff != in_zenodo:
            errors += 1
            print(f"::error::{field} differ between CITATION.cff and .zenodo.json")
            print(f"  CITATION.cff: {json.dumps(in_cff, ensure_ascii=False)}")
            print(f"  .zenodo.json: {json.dumps(in_zenodo, ensure_ascii=False)}")

    for message in check_zenodo(zenodo):
        errors += 1
        print(f"::error::.zenodo.json {message}")

    if errors == 0:
        print("CITATION.cff and .zenodo.json are valid and in sync")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
