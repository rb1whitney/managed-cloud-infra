"""Settings that exist once per account or project must not live in code that runs once per cluster."""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SHARED = (
    "aws_s3_account_public_access_block", "aws_guardduty_detector", "aws_cloudtrail",
    "google_binary_authorization_policy", "google_project_default_service_accounts",
)


def owners(resource):
    return {str(path.parent.relative_to(ROOT)) for path in ROOT.rglob("*.tf")
            if ".terraform" not in path.parts and re.search(rf'^resource "{resource}"', path.read_text(), re.M)}


class TestAccountLayer(unittest.TestCase):
    def test_each_shared_setting_has_one_owner_in_a_bootstrap_workspace(self):
        for resource in SHARED:
            cloud = "aws" if resource.startswith("aws_") else "gcp"
            self.assertEqual(owners(resource), {f"workspaces/{cloud}-bootstrap"}, resource)

    def test_cluster_workspaces_forget_what_moved_instead_of_destroying_it(self):
        baseline = ("aws_s3_account_public_access_block.baseline", "aws_cloudtrail.baseline", "aws_s3_bucket.cloudtrail",
                    *(f"aws_s3_bucket_{part}.cloudtrail" for part in (
                        "ownership_controls", "public_access_block", "versioning", "server_side_encryption_configuration",
                        "lifecycle_configuration", "policy")))
        moved = {
            "aws": ("aws_guardduty_detector.eks", "aws_guardduty_detector_feature.eks_audit_logs",
                    "aws_guardduty_detector_feature.eks_runtime_monitoring", *baseline),
            "gcp": ("google_binary_authorization_policy.temporal_allowlist",
                    "google_binary_authorization_policy.image_allowlist"),
        }
        for cloud, addresses in moved.items():
            text = "".join(path.read_text() for path in (ROOT / "modules" / cloud).glob("*.tf"))
            kept = set(re.findall(r"^removed \{\n  from = (\S+)\n  lifecycle \{\n    destroy = false\n", text, re.M))
            self.assertEqual(kept, set(addresses))


if __name__ == "__main__":
    unittest.main()
