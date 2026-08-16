Tests live in `modules/redshift-access/tests/` because Terraform's native
`terraform test` framework resolves `run` blocks against the root module
in the current working directory by default. Run them with:

```
cd modules/redshift-access
terraform init
terraform test
```

This top-level `tests/` directory is kept as the conventional location
referenced in the README and CI workflow for discoverability; it re-points
here rather than duplicating the suite.
