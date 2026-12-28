# Project overview

I'm putting a notes app (memos) on the internet at eks.abdijalil.dev, using the same tools
a real company would. Everything is built from written instructions instead of by clicking
around in AWS, so I can rebuild or delete the whole thing in minutes.

## Step 1 - Setting up
I created a home for the project (a GitHub repo) with a folder for each kind of work. I
reused a website domain I already own and added a new address under it.

## Step 2 - Running the app on my laptop
I made sure the app worked on my own computer first. It has to be assembled in a certain
order, the way a house needs a frame before walls.

## Step 3 - Giving the app a real database
I chose a proper database (Postgres) over a simple file, because real systems have several
parts that talk to each other. I checked that notes survive restarting the app.

## Step 4 - Packaging the app
I packaged the app into a sealed box (a Docker image) that runs the same way on any
computer. My first attempt broke because the box was missing some files and one small tool.

## Step 5 - Storing the package in AWS
I uploaded the package to AWS's storage for these (ECR). Each upload is labeled with a code
that matches the exact version of my work, so I always know what's running.

## Step 6 - A safe place for Terraform's notebook
Terraform is the tool that builds my AWS setup from written instructions, and it keeps a
notebook of what it has built. I made a protected storage bucket for that notebook by hand,
because it has to exist before Terraform can start.

## Step 7 - Building the foundations with Terraform
I built the private network, two ID badges (one for the cluster's manager and one for its
worker computers), a firewall for the workers, and the cluster itself, which is a manager
plus three workers in three separate data centers. I ran it by hand to see it work: 30
pieces were built and all three workers came online, then I deleted everything to avoid
paying for it.

## Step 8 - Installing ArgoCD
ArgoCD is a robot that watches my project folder and makes the cluster match whatever is
written there. Terraform installs it, and from then on ArgoCD takes over.

## Step 9 - Getting the passwords ready
A password must never be saved in the project folder, because it keeps every old version.
So the password lives in a locked AWS safe, and a helper inside the cluster fetches it for
the database. I gave that helper a badge that only lets it read that one password, and
created the app's own section of the cluster (a namespace).

## Step 10 - A place for the database's data, and a badge for the address helper
Anything stored inside a restarted piece of the app is wiped, so the database gets a
permanent disk from AWS. I added the small program that orders those disks, and a badge
for the helper that creates the website address. It can edit my domain's records and
nothing else.

## Step 11 - Turning it all on
I stored the database password in the AWS safe, built everything with Terraform, and gave ArgoCD its one starting instruction. ArgoCD then installed the helpers and the app on its own.

## Step 12 - Fixing what broke
A few things didn't work the first time: two installs had version numbers left blank, the app was reading the wrong port, and the address helper was looking in the wrong place. Each was a one-line fix. The website address now existed, and the secure padlock came later.

## Step 13 - Cleaning up
When I finished for the day, I removed the pieces AWS charges for in a specific order (address, front door, disks) and then destroyed the cluster, so nothing keeps billing.

## Step 14 - Letting GitHub sign in to AWS
Instead of storing an AWS password in GitHub, AWS trusts GitHub and gives each pipeline run a
temporary badge. I made two: one for the infrastructure pipeline and one that can only upload
to ECR. Both only work for my repo.

## Step 15 - The infrastructure pipeline
On a pull request, a robot checks my Terraform files and shows a preview of what would change.
When I merge, it builds exactly that. It has no destroy button on purpose.

## Step 16 - The app pipeline
When the app changes, a robot packages it, scans it for security flaws, uploads it to ECR and
writes the new version into the project folder. ArgoCD then updates the app. The scan stopped
the first run because of a flaw in a library, and upgrading it fixed that.

## Step 17 - Building the cluster through the pipeline
I merged a pull request and the pipeline built the cluster. The first run stopped on a login
setting. My fix would have rebuilt the whole cluster, which the preview showed, so I changed
it and the second run worked. All five apps came up healthy.

## Step 18 - The secure padlock
Traefik asks for its certificate once, at startup, before the website address exists. After it
was running, a small change made it ask again. I tested with Let's Encrypt's practice mode
first, then switched to the real one.

## Step 19 - Watching it and cleaning up
Grafana showed Traefik's numbers on a dashboard. Then I stopped ArgoCD, deleted the apps,
destroyed everything with Terraform and checked that nothing was left, including reserved IP
addresses and the website address records.