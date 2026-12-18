for pr in 1 2 3 4 5 6 7 8; do
  env -u GITHUB_TOKEN gh pr close "$pr" --delete-branch \
    --comment "Closing individual Day-1 major bumps; consolidating Dependabot rules and toolchain versions."
done