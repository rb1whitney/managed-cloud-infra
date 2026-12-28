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


if __name__ == "__main__":
    unittest.main()
